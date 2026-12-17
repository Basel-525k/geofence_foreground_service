package com.f2fk.geofence_foreground_service

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Context.ACTIVITY_SERVICE
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.core.content.ContextCompat
import com.f2fk.geofence_foreground_service.enums.GeofenceServiceAction
import com.f2fk.geofence_foreground_service.models.NotificationIconData
import com.f2fk.geofence_foreground_service.models.Zone
import com.f2fk.geofence_foreground_service.models.ZonesList
import com.f2fk.geofence_foreground_service.utils.PreviousZone
import com.f2fk.geofence_foreground_service.utils.SerialQueue
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.Utils
import com.f2fk.geofence_foreground_service.utils.ZoneBatch
import com.f2fk.geofence_foreground_service.utils.extraNameGen
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.location.LocationServices
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result

@Suppress("DEPRECATION") // Deprecated for third party Services.
fun <T> Context.isServiceRunning(service: Class<T>) =
    (getSystemService(ACTIVITY_SERVICE) as ActivityManager)
        .getRunningServices(Integer.MAX_VALUE)
        .any { it.service.className == service.name }

/** GeofenceForegroundServicePlugin */
class GeofenceForegroundServicePlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    companion object {
        const val geofenceRegisterFailure: Int = 525601
        const val geofenceRemoveFailure: Int = 525602

        // Shared by every engine in the process. Without it an add or a remove can land in the
        // middle of a batch, and the batch's rollback then undoes a call that reported success.
        private val zoneChanges = SerialQueue()
    }

    private fun changeZones(result: Result, change: (Result) -> Unit) {
        zoneChanges.run { done ->
            val answer = object : Result {
                override fun success(value: Any?) {
                    result.success(value)
                    done()
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    result.error(errorCode, errorMessage, errorDetails)
                    done()
                }

                override fun notImplemented() {
                    result.notImplemented()
                    done()
                }
            }
            try {
                change(answer)
            } catch (e: Exception) {
                Log.e("GeofenceService", "Zone change failed", e)
                answer.error("invalid_arguments", e.message, null)
            }
        }
    }

    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private lateinit var serviceIntent: Intent

    private var channelId: String? = null
    private var contentTitle: String? = null
    private var contentText: String? = null
    private var serviceId: Int? = null

    private var isInDebugMode: Boolean = false
    private var iconData: NotificationIconData? = null

    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null

    private var activityLifecycleCallbacks: Application.ActivityLifecycleCallbacks? = null

    private fun ensureResumePermissionCallbacksRegistered() {
        if (activityLifecycleCallbacks != null) return
        val app = context.applicationContext as Application
        activityLifecycleCallbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(activity: Activity) {
                if (activity === activityBinding?.activity) {
                    maybeStopServiceIfBackgroundLocationRevoked()
                }
            }

            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        }
        app.registerActivityLifecycleCallbacks(activityLifecycleCallbacks!!)
    }

    private fun unregisterResumePermissionCallbacks() {
        val cb = activityLifecycleCallbacks ?: return
        (context.applicationContext as Application).unregisterActivityLifecycleCallbacks(cb)
        activityLifecycleCallbacks = null
    }

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(
            flutterPluginBinding.binaryMessenger,
            "ps.byshy.geofence/foreground_geofence_foreground_service"
        )
        channel.setMethodCallHandler(this)
        context = flutterPluginBinding.applicationContext
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        try {
            when (call.method) {
                ApiMethods.startGeofencingService -> startGeofencingService(call, result)
                ApiMethods.stopGeofencingService -> stopGeofencingService(result)
                ApiMethods.isForegroundServiceRunning ->
                    result.success(context.isServiceRunning(GeofenceForegroundService::class.java))
                ApiMethods.addGeofence -> {
                    val zone = Zone.fromJson(argumentsMap(call.arguments))
                    changeZones(result) { addGeofence(zone, it) }
                }
                ApiMethods.addGeoFences -> {
                    val zones = ZonesList.fromJson(argumentsMap(call.arguments))
                    changeZones(result) { addGeoFences(zones, it) }
                }
                ApiMethods.removeGeofence -> {
                    val zoneId = call.argument<String>(Constants.zoneId)
                    if (zoneId.isNullOrBlank()) {
                        result.error("invalid_arguments", "zone_id is required", null)
                    } else {
                        changeZones(result) { removeGeofence(listOf(zoneId), it) }
                    }
                }
                ApiMethods.removeAllGeoFences -> changeZones(result) { removeAllGeoFences(it) }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            // A malformed payload must come back as an error, not as an uncaught exception.
            Log.e("GeofenceService", "Method ${call.method} failed", e)
            result.error("invalid_arguments", e.message, null)
        }
    }

    private fun startGeofencingService(call: MethodCall, result: Result) {
        try {
            SharedPreferenceHelper.saveCallbackDispatcherHandleKey(
                context,
                call.argument<Number>(Constants.callbackHandle)!!.toLong()
            )

            channelId = call.argument<String>(Constants.channelId)
            contentTitle = call.argument<String>(Constants.contentTitle)
            contentText = call.argument<String>(Constants.contentText)
            serviceId = call.argument<Int>(Constants.serviceId)
            isInDebugMode = call.argument<Boolean>(Constants.isInDebugMode) ?: false
            SharedPreferenceHelper.saveIsInDebugMode(context, isInDebugMode)
            SharedPreferenceHelper.saveLocationUpdateMode(
                context,
                call.argument<String>(Constants.locationUpdateMode) ?: "highAccuracy"
            )

            val iconDataJson: Map<String, Any>? = call.argument<Map<String, Any>>(
                Constants.iconData
            )
            if (iconDataJson != null) {
                iconData = NotificationIconData.fromJson(iconDataJson)
            }
            serviceIntent = serviceIntent(GeofenceServiceAction.SETUP.toString())
            val channel = NotificationChannel(
                channelId,
                "Geofence foreground service",
                NotificationManager.IMPORTANCE_HIGH
            )
            channel.description = "A channel for receiving geofencing notifications"

            // Use the application context: the plugin can be attached with no Activity (e.g. a
            // background engine), and an Activity-less call must not silently fail.
            val notificationManager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

            notificationManager.createNotificationChannel(channel)

            ContextCompat.startForegroundService(context, serviceIntent)
            result.success(true)
        } catch (e: Exception) {
            Log.e("GeofenceService", "startGeofencingService failed", e)
            result.success(false)
        }
    }

    private fun stopGeofencingService(result: Result) {
        try {
            sendStopServiceIntent()
            result.success(true)
        } catch (e: Exception) {
            result.success(false)
        }
    }

    private fun sendStopServiceIntent() {
        SharedPreferenceHelper.setServiceActive(context, false)
        val stopIntent = Intent(context, GeofenceForegroundService::class.java).apply {
            putExtra(context.extraNameGen(Constants.geofenceAction), GeofenceServiceAction.STOP.name)
        }
        context.startService(stopIntent)
    }

    private fun maybeStopServiceIfBackgroundLocationRevoked() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        if (!context.isServiceRunning(GeofenceForegroundService::class.java)) return
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_BACKGROUND_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            try {
                sendStopServiceIntent()
            } catch (_: Exception) {
            }
        }
    }

    private fun serviceIntent(geofenceAction: String) : Intent =
        Intent(context, GeofenceForegroundService::class.java)
            .putExtra(context.extraNameGen(Constants.geofenceAction), geofenceAction)
            .putExtra(context.extraNameGen(Constants.appIcon), getIconResId(iconData))
            .putExtra(context.extraNameGen(Constants.channelId), channelId)
            .putExtra(context.extraNameGen(Constants.contentTitle), contentTitle)
            .putExtra(context.extraNameGen(Constants.contentText), contentText)
            .putExtra(context.extraNameGen(Constants.serviceId), serviceId)

    private fun addGeofence(zone: Zone, result: Result) {
        GeofenceRegistrar.register(context, zone) { success, code, message, details ->
            if (success) {
                result.success(true)
            } else {
                result.error(code, message, details)
            }
        }
    }

    private fun addGeoFences(zones: ZonesList, result: Result) {
        ZoneBatch.add(
            zones.zones ?: emptyList(),
            batchBackend,
            now = System::currentTimeMillis
        ) { error ->
            if (error == null) {
                result.success(true)
            } else {
                result.error(error.code, error.message, error.details)
            }
        }
    }

    private class RegistrationError(val code: String, val message: String?, val details: Any?)

    private val batchBackend = object : ZoneBatch.Backend<RegistrationError> {
        override fun previous(zoneId: String) = PreviousZone(
            wasRegistered = zoneId in SharedPreferenceHelper.getRegisteredGeofenceZoneIds(context),
            storedJson = SharedPreferenceHelper.getStoredZones(context)[zoneId],
            registeredAtMs = SharedPreferenceHelper.getZoneRegisteredAt(context, zoneId)
        )

        override fun mayHaveRegistered(error: RegistrationError) = error.code == GeofenceCalls.ERROR_TIMEOUT

        override fun validate(zone: Zone) = GeofenceRegistrar.validate(context, zone)
            ?.let { RegistrationError(it.code, it.message, it.details) }

        override fun register(zone: Zone, result: (RegistrationError?) -> Unit) {
            GeofenceRegistrar.register(context, zone) { success, code, message, details ->
                result(if (success) null else RegistrationError(code, message, details))
            }
        }

        override fun restore(zone: Zone, expiresInMs: Long?, registeredAtMs: Long?, next: () -> Unit) {
            GeofenceRegistrar.register(
                context,
                zone,
                GeofenceRegistrar.Restoring.afterFailedBatch(expiresInMs, registeredAtMs)
            ) { success, code, message, _ ->
                if (!success) {
                    Log.e("GeofenceService", "Could not restore zone ${zone.zoneId} after a failed batch ($code): $message")
                }
                next()
            }
        }

        override fun remove(zoneId: String, next: () -> Unit) {
            GeofenceCalls.run(
                GeofenceCalls.REMOVE,
                listOf(zoneId),
                start = { geofencingClient().removeGeofences(listOf(zoneId)) },
                commit = ::forgetZones
            ) { e ->
                if (e != null) {
                    Log.e("GeofenceService", "Could not remove zone $zoneId after a failed batch", e)
                }
                next()
            }
        }
    }

    private fun removeErrorCode(e: Exception) =
        if (e is GeofenceCalls.TimeoutError) GeofenceCalls.ERROR_TIMEOUT else geofenceRemoveFailure.toString()

    private fun forgetZones(zoneIds: List<String>) {
        zoneIds.forEach { id ->
            SharedPreferenceHelper.removeRegisteredGeofenceZoneId(context, id)
            SharedPreferenceHelper.removeStoredZone(context, id)
        }
    }

    private fun removeGeofence(geofenceRequestIds: List<String>, result: Result) {
        GeofenceCalls.run(
            GeofenceCalls.REMOVE,
            geofenceRequestIds,
            start = { geofencingClient().removeGeofences(geofenceRequestIds) },
            commit = ::forgetZones
        ) { e ->
            if (e == null) {
                result.success(true)
            } else {
                result.error(removeErrorCode(e), e.message, e.stackTraceToString())
            }
        }
    }

    private fun removeAllGeoFences(result: Result) {
        val zoneIds = (
            SharedPreferenceHelper.getRegisteredGeofenceZoneIds(context) +
                SharedPreferenceHelper.getStoredZones(context).keys
            ).toList()
        if (zoneIds.isEmpty()) {
            result.success(true)
            return
        }
        GeofenceCalls.run(
            GeofenceCalls.REMOVE,
            zoneIds,
            start = { geofencingClient().removeGeofences(zoneIds) },
            // Only these ids: if the answer comes late, other zones may have been added since.
            commit = ::forgetZones
        ) { e ->
            if (e == null) {
                result.success(true)
            } else {
                result.error(removeErrorCode(e), e.message, e.stackTraceToString())
            }
        }
    }

    private fun geofencingClient() : GeofencingClient = LocationServices.getGeofencingClient(context)

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        unregisterResumePermissionCallbacks()
        activity = binding.activity
        activityBinding = binding
        ensureResumePermissionCallbacksRegistered()
    }

    override fun onDetachedFromActivityForConfigChanges() {
        unregisterResumePermissionCallbacks()
        activityBinding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        unregisterResumePermissionCallbacks()
        activity = binding.activity
        activityBinding = binding
        ensureResumePermissionCallbacksRegistered()
    }

    override fun onDetachedFromActivity() {
        unregisterResumePermissionCallbacks()
        activityBinding = null
        activity = null
    }

    private fun getIconResId(iconData: NotificationIconData?): Int {
        return if (iconData == null) {
            getIconResIdFromAppInfo()
        } else {
            getIconResIdFromIconData(iconData)
        }
    }

    private fun getIconResIdFromIconData(iconData: NotificationIconData): Int {
        val resType = iconData.resType
        val resPrefix = iconData.resPrefix
        val name = iconData.name
        if (resType.isEmpty() || resPrefix.isEmpty() || name.isEmpty()) {
            return 0
        }

        val resName = if (resPrefix.contains("ic")) {
            String.format("ic_%s", name)
        } else {
            String.format("img_%s", name)
        }

        return context.resources.getIdentifier(resName, resType, context.packageName)
    }

    private fun getIconResIdFromAppInfo(): Int {
        return context.applicationInfo.icon
    }

    private fun argumentsMap(arguments: Any?): Map<String, Any> {
        return arguments as? Map<String, Any> ?: emptyMap()
    }
}
