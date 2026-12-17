package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.models.Zone
import org.junit.Assert.assertEquals
import org.junit.Test

class ZoneRestoreTest {
    private class FakeBackend(var registeredAt: Long?) : ZoneRestore.Backend {
        val calls = mutableListOf<String>()

        override fun registeredAtMs(zoneId: String) = registeredAt

        override fun recordRegisteredAt(zoneId: String, registeredAtMs: Long) {
            registeredAt = registeredAtMs
            calls += "record $zoneId at=$registeredAtMs"
        }

        override fun register(zone: Zone, expiresInMs: Long?, registeredAtMs: Long?, next: () -> Unit) {
            calls += "register ${zone.zoneId} expiresIn=$expiresInMs at=$registeredAtMs"
            next()
        }

        override fun remove(zoneId: String, next: () -> Unit) {
            calls += "remove $zoneId"
            next()
        }
    }

    private fun zone(expirationDuration: Long?) =
        Zone("z", 100f, null, null, 1, expirationDuration, null, null)

    private fun restore(
        duration: Long?,
        registeredAt: Long?,
        now: Long,
        backend: FakeBackend = FakeBackend(registeredAt)
    ): List<String> {
        backend.calls.clear()
        var completions = 0
        ZoneRestore.restore(zone(duration), backend, { now }) { completions++ }
        assertEquals("next must be called exactly once", 1, completions)
        return backend.calls.toList()
    }

    @Test
    fun anExpiredZoneIsRemoved() {
        assertEquals(listOf("remove z"), restore(60_000, registeredAt = 1_000, now = 500_000))
    }

    @Test
    fun aZoneExpiringExactlyNowIsRemoved() {
        assertEquals(listOf("remove z"), restore(60_000, registeredAt = 1_000, now = 61_000))
    }

    @Test
    fun aZoneWithOneMillisecondLeftIsRestoredForThatMillisecond() {
        assertEquals(
            listOf("register z expiresIn=1 at=1000"),
            restore(60_000, registeredAt = 1_000, now = 60_999)
        )
    }

    @Test
    fun aPartlyElapsedZoneIsRestoredForTheRemainingTime() {
        assertEquals(
            listOf("register z expiresIn=15000 at=1000"),
            restore(60_000, registeredAt = 1_000, now = 46_000)
        )
    }

    @Test
    fun repeatedRestoresCountFromTheOriginalRegistration() {
        val backend = FakeBackend(1_000)
        restore(60_000, 1_000, now = 21_000, backend = backend)
        assertEquals(
            listOf("register z expiresIn=10000 at=1000"),
            restore(60_000, 1_000, now = 51_000, backend = backend)
        )
    }

    @Test
    fun aZeroDurationZoneIsRemoved() {
        assertEquals(listOf("remove z"), restore(0, registeredAt = 1_000, now = 1_000))
    }

    @Test
    fun aClockSetBackNeverExtendsTheZonePastItsDuration() {
        assertEquals(
            listOf("register z expiresIn=60000 at=100000"),
            restore(60_000, registeredAt = 100_000, now = 1_000)
        )
    }

    @Test
    fun aZoneWithNoExpirationIsRestoredUnchanged() {
        assertEquals(
            listOf("register z expiresIn=null at=1000"),
            restore(null, registeredAt = 1_000, now = Long.MAX_VALUE)
        )
        assertEquals(
            listOf("register z expiresIn=null at=null"),
            restore(null, registeredAt = null, now = 500_000)
        )
    }

    @Test
    fun aNegativeDurationNeverExpires() {
        assertEquals(
            listOf("register z expiresIn=-1 at=1000"),
            restore(-1, registeredAt = 1_000, now = Long.MAX_VALUE)
        )
        assertEquals(
            listOf("register z expiresIn=-1 at=null"),
            restore(-1, registeredAt = null, now = 500_000)
        )
    }

    @Test
    fun aLegacyZoneWithAnExpiryGetsItsFullDurationCountedFromNow() {
        assertEquals(
            listOf("record z at=500000", "register z expiresIn=60000 at=500000"),
            restore(60_000, registeredAt = null, now = 500_000)
        )
    }

    @Test
    fun aLegacyZoneIsGrantedItsFullDurationOnlyOnce() {
        val backend = FakeBackend(null)
        restore(60_000, null, now = 500_000, backend = backend)
        assertEquals(
            listOf("register z expiresIn=20000 at=500000"),
            restore(60_000, null, now = 540_000, backend = backend)
        )
        assertEquals(listOf("remove z"), restore(60_000, null, now = 560_000, backend = backend))
    }
}
