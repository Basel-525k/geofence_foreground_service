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
import com.f2fk.geofence_foreground_service.utils.PreviousZone
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.ZoneBatch
import com.f2fk.geofence_foreground_service.utils.extraNameGen
import com.f2fk.geofence_foreground_service.utils.toNotificationIconData
import com.f2fk.geofence_foreground_service.utils.toZone
import com.f2fk.geofence_foreground_service.utils.wireName
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.location.LocationServices
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

@Suppress("DEPRECATION") // Deprecated for third party Services.
fun <T> Context.isServiceRunning(service: Class<T>) =
    (getSystemService(ACTIVITY_SERVICE) as ActivityManager)
        .getRunningServices(Integer.MAX_VALUE)
        .any { it.service.className == service.name }

/** GeofenceForegroundServicePlugin */
class GeofenceForegroundServicePlugin : FlutterPlugin, GeofenceHostApi, ActivityAware {
    companion object {
        const val geofenceRegisterFailure: Int = 525601
        const val geofenceRemoveFailure: Int = 525602
    }

    private fun changeZones(callback: (Result<Boolean>) -> Unit, change: ((Result<Boolean>) -> Unit) -> Unit) {
        GeofenceCalls.zoneChanges.run { done ->
            val answer = { result: Result<Boolean> ->
                callback(result)
                done()
            }
            try {
                change(answer)
            } catch (e: Exception) {
                Log.e("GeofenceService", "Zone change failed", e)
                answer(failure("invalid_arguments", e.message))
            }
        }
    }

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
        GeofenceHostApi.setUp(flutterPluginBinding.binaryMessenger, this)
        context = flutterPluginBinding.applicationContext
        // A reboot or an app update whose broadcast never reached GeofenceBootReceiver.
        try {
            GeofenceRestorer.restoreIfMissed(context)
        } catch (e: Exception) {
            Log.e("GeofenceService", "Could not check for missed restores", e)
        }
    }

    // Error codes are the ones the method channel used. Anything not wrapped in a FlutterError
    // would reach Dart with the exception's class name as its code.
    private fun failure(code: String, message: String?, details: Any? = null) =
        Result.failure<Boolean>(FlutterError(code, message, details))

    /** A malformed payload must come back as an error, not as an uncaught exception. */
    private inline fun <T> orInvalidArguments(method: String, block: () -> T): T =
        try {
            block()
        } catch (e: Exception) {
            Log.e("GeofenceService", "Method $method failed", e)
            throw FlutterError("invalid_arguments", e.message, null)
        }

    override fun isForegroundServiceRunning(): Boolean = orInvalidArguments("isForegroundServiceRunning") {
        // One that is only waiting for handlers is stopped as far as the app is concerned. It
        // has to call start again to keep it.
        context.isServiceRunning(GeofenceForegroundService::class.java) && !GeofenceForegroundService.isStopping
    }

    override fun addGeofence(zone: ZoneMessage, callback: (Result<Boolean>) -> Unit) {
        val mapped = try {
            orInvalidArguments("addGeofence") { zone.toZone() }
        } catch (e: FlutterError) {
            callback(Result.failure(e))
            return
        }
        changeZones(callback) {
            // As a batch, so that the zone it replaces is put back if this fails.
            if (mapped.repeatInitialTrigger) registerZones(listOf(mapped), it) else registerZone(mapped, it)
        }
    }

    override fun addGeoFences(zones: List<ZoneMessage>, callback: (Result<Boolean>) -> Unit) {
        val mapped = try {
            orInvalidArguments("addGeoFences") { zones.map { it.toZone() } }
        } catch (e: FlutterError) {
            callback(Result.failure(e))
            return
        }
        changeZones(callback) { registerZones(mapped, it) }
    }

    override fun removeGeofence(zoneId: String, callback: (Result<Boolean>) -> Unit) {
        if (zoneId.isBlank()) {
            callback(failure("invalid_arguments", "zone_id is required"))
        } else {
            changeZones(callback) { removeZones(listOf(zoneId), it) }
        }
    }

    override fun removeAllGeoFences(callback: (Result<Boolean>) -> Unit) {
        changeZones(callback) { removeAllZones(it) }
    }

    override fun startGeofencingService(request: StartServiceMessage): Boolean {
        try {
            SharedPreferenceHelper.saveCallbackDispatcherHandleKey(context, request.callbackHandle)

            channelId = request.notificationChannelId
            contentTitle = request.contentTitle
            contentText = request.contentText
            // An id outside the Int range failed the start before; it still does.
            serviceId = request.serviceId?.let { Math.toIntExact(it) }
            isInDebugMode = request.isInDebugMode
            SharedPreferenceHelper.saveIsInDebugMode(context, isInDebugMode)
            SharedPreferenceHelper.saveLocationUpdateMode(context, request.locationUpdateMode.wireName)

            val iconMessage = request.iconData
            if (iconMessage != null) {
                iconData = iconMessage.toNotificationIconData()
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
            return true
        } catch (e: Exception) {
            Log.e("GeofenceService", "startGeofencingService failed", e)
            return false
        }
    }

    override fun stopGeofencingService(): Boolean {
        return try {
            sendStopServiceIntent()
            true
        } catch (e: Exception) {
            false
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

    private fun registerZone(zone: Zone, result: (Result<Boolean>) -> Unit) {
        GeofenceRegistrar.register(context, zone) { success, code, message, details ->
            if (success) {
                result(Result.success(true))
            } else {
                result(failure(code, message, details))
            }
        }
    }

    private fun registerZones(zones: List<Zone>, result: (Result<Boolean>) -> Unit) {
        ZoneBatch.add(
            zones,
            batchBackend,
            now = System::currentTimeMillis
        ) { error ->
            if (error == null) {
                result(Result.success(true))
            } else {
                result(failure(error.code, error.message, error.details))
            }
        }
    }

    private class RegistrationError(
        val code: String,
        val message: String?,
        val details: Any?,
        /** The zone that was monitored under this id is gone. */
        val replacedIsGone: Boolean = false
    )

    private val batchBackend = object : ZoneBatch.Backend<RegistrationError> {
        override fun previous(zoneId: String) = PreviousZone(
            wasRegistered = zoneId in SharedPreferenceHelper.getRegisteredGeofenceZoneIds(context),
            storedJson = SharedPreferenceHelper.getStoredZones(context)[zoneId],
            registeredAtMs = SharedPreferenceHelper.getZoneRegisteredAt(context, zoneId)
        )

        override fun mayHaveRegistered(error: RegistrationError) = error.code == GeofenceCalls.ERROR_TIMEOUT || error.replacedIsGone

        override fun validate(zone: Zone) = GeofenceRegistrar.validate(context, zone)
            ?.let { RegistrationError(it.code, it.message, it.details) }

        override fun register(zone: Zone, result: (RegistrationError?) -> Unit) {
            if (zone.repeatInitialTrigger) {
                removeAndRegister(zone, result)
                return
            }
            GeofenceRegistrar.register(context, zone) { success, code, message, details ->
                result(if (success) null else RegistrationError(code, message, details))
            }
        }

        /**
         * Play services keeps what it knows of a geofence that is added again: it stays silent
         * about the device being inside. Only one that it does not have gets its initial trigger.
         */
        private fun removeAndRegister(zone: Zone, result: (RegistrationError?) -> Unit) {
            GeofenceCalls.run(
                GeofenceCalls.REMOVE,
                listOf(zone.zoneId),
                start = { geofencingClient().removeGeofences(listOf(zone.zoneId)) },
                // Still recorded, so that a restore brings it back if the app is killed here.
                commit = {}
            ) { e ->
                if (e != null) {
                    result(RegistrationError(removeErrorCode(e), e.message, e.stackTraceToString()))
                    return@run
                }
                GeofenceRegistrar.register(context, zone) { success, code, message, details ->
                    if (success) {
                        result(null)
                    } else {
                        // After a timeout it may still be registered.
                        if (code != GeofenceCalls.ERROR_TIMEOUT) forgetZones(listOf(zone.zoneId))
                        result(RegistrationError(code, message, details, replacedIsGone = true))
                    }
                }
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

    private fun removeZones(geofenceRequestIds: List<String>, result: (Result<Boolean>) -> Unit) {
        GeofenceCalls.run(
            GeofenceCalls.REMOVE,
            geofenceRequestIds,
            start = { geofencingClient().removeGeofences(geofenceRequestIds) },
            commit = ::forgetZones
        ) { e ->
            if (e == null) {
                result(Result.success(true))
            } else {
                result(failure(removeErrorCode(e), e.message, e.stackTraceToString()))
            }
        }
    }

    private fun removeAllZones(result: (Result<Boolean>) -> Unit) {
        val zoneIds = (
            SharedPreferenceHelper.getRegisteredGeofenceZoneIds(context) +
                SharedPreferenceHelper.getStoredZones(context).keys
            ).toList()
        if (zoneIds.isEmpty()) {
            result(Result.success(true))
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
                result(Result.success(true))
            } else {
                result(failure(removeErrorCode(e), e.message, e.stackTraceToString()))
            }
        }
    }

    private fun geofencingClient() : GeofencingClient = LocationServices.getGeofencingClient(context)

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        GeofenceHostApi.setUp(binding.binaryMessenger, null)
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
}
