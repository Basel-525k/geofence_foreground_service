package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.models.Zone

/**
 * Decides whether a transition from Play services reaches Dart.
 *
 * Play services can still fire a geofence shortly after it was removed, report a transition the
 * zone did not ask for (an initial enter on an exit-only zone), and keep a geofence alive past
 * its expiration. The plugin's own record of the zone is the truth, as on iOS.
 */
object TriggerFilter {
    enum class Decision { DELIVER, DROP, EXPIRED }

    /**
     * @param zone the stored zone, or null if none is stored for the id. Zones saved by versions
     *   that did not store the zone itself, and zones whose add has not completed yet, are not
     *   stored; their events are delivered unchecked.
     * @param wasRemoved whether the zone was removed through the plugin and not added again.
     */
    fun decide(
        zone: Zone?,
        wasRemoved: Boolean,
        transition: Int,
        registeredAtMs: Long?,
        nowMs: Long
    ): Decision {
        if (wasRemoved) return Decision.DROP
        if (zone == null) return Decision.DELIVER
        if (zone.triggers and transition == 0) return Decision.DROP
        val duration = zone.expirationDuration
        if (duration != null && registeredAtMs != null && timeLeftMs(duration, registeredAtMs, nowMs) <= 0) {
            return Decision.EXPIRED
        }
        return Decision.DELIVER
    }
}
