package com.f2fk.geofence_foreground_service

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.VisibleForTesting
import androidx.core.content.ContextCompat
import com.f2fk.geofence_foreground_service.enums.GeofenceServiceAction
import com.f2fk.geofence_foreground_service.models.Zone
import com.f2fk.geofence_foreground_service.utils.RestoreMarker
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.ZoneCodec
import com.f2fk.geofence_foreground_service.utils.ZoneRestore
import com.f2fk.geofence_foreground_service.utils.extraNameGen
import com.f2fk.geofence_foreground_service.utils.updateSettleLeftMs
import com.google.android.gms.location.LocationServices
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Re-registers persisted zones. Google Play services drops geofences on reboot and on app
 * update, so without this a device restart silently stops all geofencing. Zones with an expiry
 * come back only for the time they have left; see [ZoneRestore].
 */
object GeofenceRestorer {
    private const val TAG = "GeofenceRestorer"

    // BroadcastReceiver.goAsync() gives roughly 10 seconds; stay safely under it. The update
    // broadcast, which waits UPDATE_SETTLE_MS first, is a background one and gets 60.
    private const val TIMEOUT_MS = 8_000L

    /**
     * For when the plugin starts: restores if a reboot or an update happened whose broadcast
     * never reached [GeofenceBootReceiver].
     */
    fun restoreIfMissed(context: Context) {
        val waitMs = if (RestoreMarker.isRestorePending(context)) {
            updateSettleLeftMs(RestoreMarker.updatedAtMs(context), System.currentTimeMillis())
        } else {
            0
        }
        restoreAfter(context, waitMs, restoreIfUnknown = false) {}
    }

    /**
     * Restores after [waitMs], unless somebody else did by then. The restore is claimed only
     * after the wait: if the process dies during it, the next start of the app restores.
     */
    fun restoreAfter(
        context: Context,
        waitMs: Long,
        restoreIfUnknown: Boolean,
        onComplete: () -> Unit
    ) {
        val claimAndRestore = {
            if (RestoreMarker.claim(context, restoreIfUnknown)) {
                Log.i(TAG, "Restoring zones after a reboot or an update")
                restore(context, onComplete)
            } else {
                onComplete()
            }
        }
        if (waitMs > 0) {
            Handler(Looper.getMainLooper()).postDelayed(claimAndRestore, waitMs)
        } else {
            claimAndRestore()
        }
    }

    /** Restores now, without claiming it. Public only for the example app's device tests. */
    @VisibleForTesting
    fun restore(context: Context, onComplete: () -> Unit) {
        val appContext = context.applicationContext
        val finished = AtomicBoolean(false)
        val finish = {
            if (finished.compareAndSet(false, true)) onComplete()
        }

        Handler(Looper.getMainLooper()).postDelayed({
            if (!finished.get()) {
                Log.w(TAG, "Timed out while restoring geofences")
                finish()
            }
        }, TIMEOUT_MS)

        // The app may be running by now and changing zones itself.
        GeofenceCalls.zoneChanges.run { done ->
            val onRestored = {
                restartServiceIfNeeded(appContext)
                finish()
                done()
            }
            try {
                restoreZones(appContext, onRestored)
            } catch (e: Exception) {
                // Without an answer every later zone change would wait forever.
                Log.e(TAG, "Could not restore the zones", e)
                onRestored()
            }
        }
    }

    private fun restoreZones(appContext: Context, onRestored: () -> Unit) {
        val zones = SharedPreferenceHelper.getStoredZones(appContext)
        if (zones.isEmpty()) {
            onRestored()
            return
        }

        val remaining = AtomicInteger(zones.size)
        zones.forEach { (zoneId, json) ->
            val zone = try {
                ZoneCodec.decode(json)
            } catch (e: Exception) {
                Log.e(TAG, "Dropping unreadable stored zone $zoneId", e)
                SharedPreferenceHelper.removeStoredZone(appContext, zoneId)
                if (remaining.decrementAndGet() == 0) onRestored()
                return@forEach
            }

            ZoneRestore.restore(zone, backend(appContext), System::currentTimeMillis) {
                if (remaining.decrementAndGet() == 0) onRestored()
            }
        }
    }

    private fun backend(context: Context) = object : ZoneRestore.Backend {
        override fun registeredAtMs(zoneId: String) =
            SharedPreferenceHelper.getZoneRegisteredAt(context, zoneId)

        override fun recordRegisteredAt(zoneId: String, registeredAtMs: Long) =
            SharedPreferenceHelper.saveZoneRegisteredAt(context, zoneId, registeredAtMs)

        override fun register(zone: Zone, expiresInMs: Long?, registeredAtMs: Long?, next: () -> Unit) {
            GeofenceRegistrar.register(
                context,
                zone,
                GeofenceRegistrar.Restoring.afterReboot(expiresInMs, registeredAtMs)
            ) { success, code, message, _ ->
                if (success) {
                    Log.i(TAG, "Restored geofence ${zone.zoneId}")
                } else {
                    Log.w(TAG, "Could not restore zone ${zone.zoneId} ($code): $message")
                }
                next()
            }
        }

        override fun remove(zoneId: String, next: () -> Unit) {
            val stored = SharedPreferenceHelper.getStoredZones(context)[zoneId]
            val registeredAt = SharedPreferenceHelper.getZoneRegisteredAt(context, zoneId)
            GeofenceCalls.run(
                GeofenceCalls.REMOVE,
                listOf(zoneId),
                start = { LocationServices.getGeofencingClient(context).removeGeofences(listOf(zoneId)) },
                commit = {
                    // The app may have registered the id again while this was in flight.
                    if (SharedPreferenceHelper.getStoredZones(context)[zoneId] == stored &&
                        SharedPreferenceHelper.getZoneRegisteredAt(context, zoneId) == registeredAt
                    ) {
                        SharedPreferenceHelper.removeRegisteredGeofenceZoneId(context, zoneId)
                        SharedPreferenceHelper.removeStoredZone(context, zoneId)
                    }
                }
            ) { e ->
                if (e == null) {
                    Log.i(TAG, "Removed expired geofence $zoneId")
                } else {
                    // State is kept, so the next restore tries again. It is never re-registered.
                    Log.w(TAG, "Could not remove expired zone $zoneId", e)
                }
                next()
            }
        }
    }

    /**
     * Best effort: bring the service back if the user had it running. Android may refuse a
     * foreground start from the background; the service handles that and stops cleanly, and
     * geofence transitions will start it again.
     */
    private fun restartServiceIfNeeded(context: Context) {
        if (!SharedPreferenceHelper.isServiceActive(context)) return
        val config = SharedPreferenceHelper.getServiceConfig(context) ?: return
        try {
            val intent = Intent(context, GeofenceForegroundService::class.java)
                .putExtra(context.extraNameGen(Constants.geofenceAction), GeofenceServiceAction.SETUP.toString())
                .putExtra(context.extraNameGen(Constants.appIcon), config.appIcon)
                .putExtra(context.extraNameGen(Constants.channelId), config.channelId)
                .putExtra(context.extraNameGen(Constants.contentTitle), config.contentTitle)
                .putExtra(context.extraNameGen(Constants.contentText), config.contentText)
                .putExtra(Constants.serviceId, config.serviceId)
            ContextCompat.startForegroundService(context, intent)
        } catch (e: Exception) {
            Log.w(TAG, "Could not restart the geofence service", e)
        }
    }
}
