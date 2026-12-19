package com.f2fk.geofence_foreground_service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.f2fk.geofence_foreground_service.utils.UPDATE_SETTLE_MS

/** Re-registers geofences after a device reboot or an app update. */
class GeofenceBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        when (intent?.action) {
            Intent.ACTION_BOOT_COMPLETED -> restore(context, waitMs = 0)
            // Counted from the broadcast, not from the update: a busy device delivers it late.
            Intent.ACTION_MY_PACKAGE_REPLACED -> restore(context, waitMs = UPDATE_SETTLE_MS)
        }
    }

    private fun restore(context: Context, waitMs: Long) {
        val pendingResult = goAsync()
        GeofenceRestorer.restoreAfter(context, waitMs, restoreIfUnknown = true) {
            pendingResult.finish()
        }
    }
}
