package com.f2fk.geofence_foreground_service

import android.Manifest
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import androidx.annotation.VisibleForTesting
import androidx.core.app.ActivityCompat
import com.f2fk.geofence_foreground_service.builders.GeofenceBuilder
import com.f2fk.geofence_foreground_service.builders.GeofencingRequestBuilder
import com.f2fk.geofence_foreground_service.enums.GeofenceServiceAction
import com.f2fk.geofence_foreground_service.models.Zone
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.ZoneCodec
import com.f2fk.geofence_foreground_service.utils.extraNameGen
import com.google.android.gms.location.LocationServices

/**
 * Single place that registers a [Zone] with Google Play services. Used by the method channel
 * handler and by [GeofenceRestorer] so both produce identical registrations.
 */
object GeofenceRegistrar {
    const val ERROR_NOT_INITIALIZED = "1"
    const val ERROR_PERMISSION_DENIED = "permission_denied"
    const val ERROR_INVALID_ZONE = "invalid_zone"
    const val ERROR_REGISTER_FAILURE = "525601"

    /**
     * A registration that puts a persisted zone back: only the time it has left, and its original
     * registration time.
     */
    class Restoring private constructor(
        val expiresInMs: Long?,
        val registeredAtMs: Long?,
        val fireInitialTrigger: Boolean
    ) {
        companion object {
            /**
             * Play services dropped the zone (reboot, app update), so the device's current state
             * is reported again, as on a normal registration.
             */
            fun afterReboot(expiresInMs: Long?, registeredAtMs: Long?) =
                Restoring(expiresInMs, registeredAtMs, fireInitialTrigger = true)

            /** A failed batch is being undone: nothing changed for the zone, so nothing fires. */
            fun afterFailedBatch(expiresInMs: Long?, registeredAtMs: Long?) =
                Restoring(expiresInMs, registeredAtMs, fireInitialTrigger = false)
        }
    }

    class Failure(val code: String, val message: String?, val details: Any? = null)

    /** Makes registration of matching zone ids fail as if Play services had rejected them. */
    @VisibleForTesting
    var failRegistrationForTesting: ((zoneId: String) -> Boolean)? = null

    /** Everything that can be known to fail without asking Play services, or null if all is well. */
    fun validate(context: Context, zone: Zone): Failure? {
        if (!SharedPreferenceHelper.hasCallbackHandle(context)) {
            return Failure(
                ERROR_NOT_INITIALIZED,
                "You have not properly initialized the Flutter Geofence foreground service Plugin. " +
                    "You should ensure you have called the 'startGeofencingService' function first! " +
                    "The `callbackDispatcher` is a top level function. See example in repository."
            )
        }

        if (ActivityCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_FINE_LOCATION
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            return Failure(ERROR_PERMISSION_DENIED, "ACCESS_FINE_LOCATION permission is not granted.")
        }

        return try {
            GeofenceBuilder(zone).build()
            null
        } catch (e: IllegalArgumentException) {
            Failure(ERROR_INVALID_ZONE, e.message)
        }
    }

    fun initialTriggerFor(zoneTrigger: Int?, restoring: Restoring?): Int? =
        if (restoring == null || restoring.fireInitialTrigger) zoneTrigger else 0

    /** Invoked exactly once with (success, errorCode, message, details). */
    fun register(
        context: Context,
        zone: Zone,
        restoring: Restoring? = null,
        done: (success: Boolean, code: String, message: String?, details: Any?) -> Unit
    ) {
        validate(context, zone)?.let {
            done(false, it.code, it.message, it.details)
            return
        }

        if (failRegistrationForTesting?.invoke(zone.zoneId) == true) {
            Handler(Looper.getMainLooper()).post {
                done(false, ERROR_REGISTER_FAILURE, "Failure injected by a test", null)
            }
            return
        }

        SharedPreferenceHelper.forgetRemovedZoneId(context, zone.zoneId)
        val geofence = GeofenceBuilder(zone, restoring?.expiresInMs ?: zone.expirationDuration).build()

        val request = GeofencingRequestBuilder(
            geofence,
            initialTriggerFor(zone.initialTrigger, restoring)
        ).build()
        val pendingIntent = pendingIntent(context, zone.zoneId)

        val registeredAtMs = if (restoring != null) restoring.registeredAtMs else System.currentTimeMillis()
        GeofenceCalls.run(
            GeofenceCalls.ADD,
            listOf(zone.zoneId),
            start = {
                LocationServices.getGeofencingClient(context).addGeofences(request, pendingIntent)
            },
            commit = {
                SharedPreferenceHelper.addRegisteredGeofenceZoneId(context, zone.zoneId)
                SharedPreferenceHelper.saveStoredZone(
                    context,
                    zone.zoneId,
                    ZoneCodec.encode(zone),
                    registeredAtMs
                )
            }
        ) { e ->
            if (e == null) {
                done(true, "", null, null)
            } else {
                val code = if (e is GeofenceCalls.TimeoutError) GeofenceCalls.ERROR_TIMEOUT else ERROR_REGISTER_FAILURE
                done(false, code, e.message, e.stackTraceToString())
            }
        }
    }

    /** Intent delivered to [GeofenceForegroundService] when a transition fires. */
    private fun triggerIntent(context: Context): Intent =
        Intent(context, GeofenceForegroundService::class.java)
            .putExtra(context.extraNameGen(Constants.geofenceAction), GeofenceServiceAction.TRIGGER.toString())

    // The request code must be stable per zone so each registration owns its PendingIntent;
    // requestCode 0 with identical Intents would collapse under FLAG_UPDATE_CURRENT.
    private fun pendingIntent(context: Context, zoneId: String): PendingIntent =
        PendingIntent.getForegroundService(
            context,
            SharedPreferenceHelper.getOrCreateRequestCode(context, zoneId),
            triggerIntent(context),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        )
}
