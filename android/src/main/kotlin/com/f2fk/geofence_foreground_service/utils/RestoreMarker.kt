package com.f2fk.geofence_foreground_service.utils

import android.content.Context
import android.provider.Settings

/**
 * Which boot and which install of the app the stored zones were last registered for.
 *
 * Google Play services drops an app's geofences on a reboot and on an update of the app, and the
 * plugin registers them again from [com.f2fk.geofence_foreground_service.GeofenceBootReceiver].
 * That broadcast can be lost: an app open during its update can be relaunched and stopped again
 * before the broadcast reaches it (seen on Samsung). So the plugin also compares this marker when
 * it starts, and restores if a reboot or an update happened that nothing restored for.
 */
object RestoreMarker {
    enum class Decision {
        /** The zones were registered for this boot and install already. */
        NOTHING,

        /** No marker yet: remember this one without restoring. */
        RECORD,

        /** A reboot or an update happened since: record it and restore. */
        RESTORE,
    }

    fun decide(stored: String?, current: String, restoreIfUnknown: Boolean): Decision = when {
        stored == current -> Decision.NOTHING
        stored == null && !restoreIfUnknown -> Decision.RECORD
        else -> Decision.RESTORE
    }

    fun current(context: Context): String {
        val bootCount = Settings.Global.getInt(
            context.contentResolver, Settings.Global.BOOT_COUNT, -1
        )
        return "$bootCount:${updatedAtMs(context)}"
    }

    /** When the app was installed or last updated, or -1 if that cannot be read. */
    fun updatedAtMs(context: Context): Long = try {
        context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
    } catch (e: Exception) {
        -1L
    }

    /** Whether [claim] would say to restore when the plugin starts. Records nothing. */
    fun isRestorePending(context: Context): Boolean =
        decide(
            SharedPreferenceHelper.getRestoreMarker(context),
            current(context),
            restoreIfUnknown = false
        ) == Decision.RESTORE

    /**
     * Records the current marker and says whether the caller should restore. Only one caller
     * per boot and install gets true, so the receiver and the plugin never both restore.
     *
     * @param restoreIfUnknown true for the receiver, whose broadcast itself says a reboot or an
     *   update happened; false when the plugin starts, where no marker just means a fresh install
     *   or an older version of the plugin.
     */
    fun claim(context: Context, restoreIfUnknown: Boolean): Boolean {
        val current = current(context)
        return SharedPreferenceHelper.swapRestoreMarker(context) { stored ->
            when (decide(stored, current, restoreIfUnknown)) {
                Decision.NOTHING -> null to false
                Decision.RECORD -> current to false
                Decision.RESTORE -> current to true
            }
        }
    }
}
