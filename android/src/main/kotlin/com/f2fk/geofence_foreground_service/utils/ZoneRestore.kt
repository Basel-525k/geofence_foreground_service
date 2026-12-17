package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.models.Zone

/**
 * Decides how a persisted zone comes back after a reboot or an app update.
 *
 * `expirationDuration` counts from the moment the app registered the zone, so a restore registers
 * only the time that is left and removes the zone once none is. Null or a negative duration
 * (`Geofence.NEVER_EXPIRE`) never expires.
 *
 * A zone with an expiry but no recorded registration time was saved by a plugin version that did
 * not record one. There is no telling how old it is, and the update that introduces this code is
 * itself what triggers its first restore, so removing it could silently drop a geofence that is
 * still valid. It gets its full duration once more, counted from this restore; the time is
 * recorded before registering, so later restores (and retries of a failed one) count from it.
 */
object ZoneRestore {
    interface Backend {
        /** When the stored zone was registered, or null if that was never recorded. */
        fun registeredAtMs(zoneId: String): Long?

        fun recordRegisteredAt(zoneId: String, registeredAtMs: Long)

        /** [expiresInMs] is the duration to register with, or null if the zone never expires. */
        fun register(zone: Zone, expiresInMs: Long?, registeredAtMs: Long?, next: () -> Unit)

        fun remove(zoneId: String, next: () -> Unit)
    }

    fun restore(zone: Zone, backend: Backend, now: () -> Long, next: () -> Unit) {
        val duration = zone.expirationDuration
        var registeredAt = backend.registeredAtMs(zone.zoneId)
        if (duration == null || duration < 0) {
            backend.register(zone, duration, registeredAt, next)
            return
        }

        val nowMs = now()
        if (registeredAt == null) {
            registeredAt = nowMs
            backend.recordRegisteredAt(zone.zoneId, nowMs)
        }
        val left = timeLeftMs(duration, registeredAt, nowMs)
        if (left > 0) {
            backend.register(zone, left, registeredAt, next)
        } else {
            backend.remove(zone.zoneId, next)
        }
    }
}
