package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.models.Zone
import com.f2fk.geofence_foreground_service.utils.TriggerFilter.Decision
import org.junit.Assert.assertEquals
import org.junit.Test

class TriggerFilterTest {
    private val enter = 1
    private val exit = 2
    private val dwell = 4

    private fun zone(triggers: Int, expirationDuration: Long? = null) =
        Zone("z", 100f, null, null, triggers, expirationDuration, null, null)

    private fun decide(
        zone: Zone?,
        transition: Int,
        wasRemoved: Boolean = false,
        registeredAt: Long? = 1_000,
        now: Long = 2_000
    ) = TriggerFilter.decide(zone, wasRemoved, transition, registeredAt, now)

    @Test
    fun aTransitionTheZoneAskedForIsDelivered() {
        assertEquals(Decision.DELIVER, decide(zone(enter or exit), enter))
        assertEquals(Decision.DELIVER, decide(zone(enter or exit), exit))
        assertEquals(Decision.DELIVER, decide(zone(dwell), dwell))
    }

    @Test
    fun aTransitionTheZoneDidNotAskForIsDropped() {
        assertEquals(Decision.DROP, decide(zone(exit), enter))
        assertEquals(Decision.DROP, decide(zone(enter), exit))
        assertEquals(Decision.DROP, decide(zone(enter or exit), dwell))
    }

    @Test
    fun aRemovedZoneIsDropped() {
        assertEquals(Decision.DROP, decide(zone(enter), enter, wasRemoved = true))
        assertEquals(Decision.DROP, decide(null, enter, wasRemoved = true))
    }

    @Test
    fun aZoneNotStoredIsDeliveredUnchecked() {
        // Saved by an older version, or its add has not completed yet.
        assertEquals(Decision.DELIVER, decide(null, enter))
        assertEquals(Decision.DELIVER, decide(null, dwell))
    }

    @Test
    fun anExpiredZoneIsReportedAsExpired() {
        val z = zone(enter, expirationDuration = 500)
        assertEquals(Decision.EXPIRED, decide(z, enter, registeredAt = 1_000, now = 1_500))
        assertEquals(Decision.EXPIRED, decide(z, enter, registeredAt = 1_000, now = 9_000))
        assertEquals(Decision.DELIVER, decide(z, enter, registeredAt = 1_000, now = 1_499))
    }

    @Test
    fun aZoneWithoutRegistrationTimeIsNotExpired() {
        assertEquals(
            Decision.DELIVER,
            decide(zone(enter, expirationDuration = 500), enter, registeredAt = null, now = 9_000)
        )
    }

    @Test
    fun theWrongTransitionIsDroppedEvenIfTheZoneExpired() {
        assertEquals(
            Decision.DROP,
            decide(zone(exit, expirationDuration = 500), enter, registeredAt = 1_000, now = 9_000)
        )
    }
}
