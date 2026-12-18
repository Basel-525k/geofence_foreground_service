package com.f2fk.geofence_foreground_service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.f2fk.geofence_foreground_service.utils.RestoreMarker

/** Re-registers geofences after a device reboot or an app update. */
class GeofenceBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        when (intent?.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                // The app may have started first and restored already.
                if (!RestoreMarker.claim(context, restoreIfUnknown = true)) return
                val pendingResult = goAsync()
                GeofenceRestorer.restore(context) { pendingResult.finish() }
            }
        }
    }
}
