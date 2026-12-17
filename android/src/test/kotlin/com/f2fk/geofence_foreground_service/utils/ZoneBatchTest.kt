package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.models.Zone
import com.google.android.gms.maps.model.LatLng
import org.junit.Assert.assertEquals
import org.junit.Test

class ZoneBatchTest {
    private val now = 100_000L
    private val log = mutableListOf<String>()
    private val outcomes = mutableListOf<String?>()
    private val previous = mutableMapOf<String, PreviousZone>()
    private val failing = mutableSetOf<String>()
    private val invalid = mutableSetOf<String>()
    private val timingOut = mutableSetOf<String>()

    private val backend = object : ZoneBatch.Backend<String> {
        override fun previous(zoneId: String) =
            this@ZoneBatchTest.previous[zoneId] ?: PreviousZone(false, null, null)

        override fun mayHaveRegistered(error: String) = error == "timeout"

        override fun validate(zone: Zone) =
            if (zone.zoneId in invalid) "${zone.zoneId} is invalid" else null

        override fun register(zone: Zone, result: (String?) -> Unit) {
            if (zone.zoneId in timingOut) {
                log += "register ${zone.zoneId}"
                result("timeout")
                return
            }
            log += "register ${zone.zoneId}"
            result(if (zone.zoneId in failing) "${zone.zoneId} failed" else null)
        }

        override fun restore(zone: Zone, expiresInMs: Long?, registeredAtMs: Long?, next: () -> Unit) {
            log += "restore ${zone.zoneId} radius=${zone.radius} expiresIn=$expiresInMs registeredAt=$registeredAtMs"
            next()
        }

        override fun remove(zoneId: String, next: () -> Unit) {
            log += "remove $zoneId"
            next()
        }
    }

    private fun zone(id: String, radius: Float = 999f, expiresIn: Long? = null) = Zone(
        id, radius, arrayListOf(LatLng(10.0, 10.0)), null, 3, expiresIn, null, 1
    )

    private fun existing(id: String, expiresIn: Long? = null, registeredAt: Long? = null) {
        previous[id] = PreviousZone(true, ZoneCodec.encode(zone(id, 100f, expiresIn)), registeredAt)
    }

    private fun add(vararg ids: String) =
        ZoneBatch.add(ids.map { zone(it) }, backend, { now }) { outcomes += it }

    /** Replaces "a", then fails on "bad", and returns what the rollback did to "a". */
    private fun rollbackOfA(): List<String> {
        // "bad" is a replacement too, so that it is attempted after "a" whatever "a" is.
        existing("bad")
        failing += "bad"
        add("a", "bad")
        assertEquals(listOf<String?>("bad failed"), outcomes)
        assertEquals(listOf("register a", "register bad"), log.take(2))
        return log.drop(2)
    }

    @Test
    fun emptyBatchSucceeds() {
        add()
        assertEquals(listOf<String?>(null), outcomes)
    }

    @Test
    fun successfulBatchUndoesNothing() {
        existing("b")
        add("a", "b")
        assertEquals(listOf("register a", "register b"), log)
        assertEquals(listOf<String?>(null), outcomes)
    }

    @Test
    fun anInvalidZoneMeansNothingIsTouched() {
        existing("a")
        invalid += "bad"
        add("a", "new", "bad")
        assertEquals(emptyList<String>(), log)
        assertEquals(listOf<String?>("bad is invalid"), outcomes)
    }

    @Test
    fun newZonesAreRegisteredBeforeReplacements() {
        existing("a")
        existing("b")
        add("a", "x", "b", "y")
        assertEquals(listOf("register x", "register y", "register a", "register b"), log)
    }

    @Test
    fun aNewZoneFailingLeavesReplacementsUntouched() {
        existing("a")
        failing += "new"
        add("a", "new")
        assertEquals(listOf("register new"), log)
    }

    @Test
    fun aNewZoneThatTimedOutIsRemovedAlongWithTheOthers() {
        timingOut += "slow"
        add("x", "slow")
        assertEquals(listOf("register x", "register slow", "remove slow", "remove x"), log)
        assertEquals(listOf<String?>("timeout"), outcomes)
    }

    @Test
    fun aZoneThatFailedOutrightIsNotRemoved() {
        failing += "new"
        add("new")
        assertEquals(listOf("register new"), log)
    }

    @Test
    fun newZoneIsRemoved() {
        assertEquals(listOf("remove a"), rollbackOfA())
    }

    @Test
    fun replacedZoneWithoutExpiryIsRestored() {
        existing("a", registeredAt = 5L)
        assertEquals(listOf("restore a radius=100.0 expiresIn=null registeredAt=5"), rollbackOfA())
    }

    @Test
    fun replacedZoneWithoutExpiryOrTimestampIsRestored() {
        existing("a")
        assertEquals(listOf("restore a radius=100.0 expiresIn=null registeredAt=null"), rollbackOfA())
    }

    @Test
    fun neverExpireSentinelIsTreatedAsNoExpiry() {
        existing("a", expiresIn = -1L)
        assertEquals(listOf("restore a radius=100.0 expiresIn=null registeredAt=null"), rollbackOfA())
    }

    @Test
    fun replacedZoneIsRestoredForTheTimeItHadLeft() {
        existing("a", expiresIn = 60_000L, registeredAt = now - 45_000L)
        assertEquals(listOf("restore a radius=100.0 expiresIn=15000 registeredAt=55000"), rollbackOfA())
    }

    @Test
    fun oneMillisecondLeftIsStillRestored() {
        existing("a", expiresIn = 60_000L, registeredAt = now - 59_999L)
        assertEquals(listOf("restore a radius=100.0 expiresIn=1 registeredAt=40001"), rollbackOfA())
    }

    @Test
    fun zoneExpiringExactlyNowIsRemoved() {
        existing("a", expiresIn = 60_000L, registeredAt = now - 60_000L)
        assertEquals(listOf("remove a"), rollbackOfA())
    }

    @Test
    fun zoneThatExpiredLongAgoIsRemoved() {
        existing("a", expiresIn = 1_000L, registeredAt = 0L)
        assertEquals(listOf("remove a"), rollbackOfA())
    }

    @Test
    fun clockMovedBackwardsNeverExtendsTheExpiry() {
        existing("a", expiresIn = 60_000L, registeredAt = now + 500_000L)
        assertEquals(listOf("restore a radius=100.0 expiresIn=60000 registeredAt=600000"), rollbackOfA())
    }

    @Test
    fun zoneWithNoSavedCopyIsRegisteredLast() {
        previous["legacy"] = PreviousZone(true, null, null)
        failing += "bad"
        add("legacy", "a", "bad")
        assertEquals(listOf("register a", "register bad", "remove a"), log)
    }

    @Test
    fun zoneWithUnreadableSavedCopyIsRegisteredLast() {
        previous["corrupt"] = PreviousZone(true, "{not json", null)
        failing += "bad"
        add("corrupt", "bad")
        assertEquals(listOf("register bad"), log)
    }

    @Test
    fun expiringZoneWithNoTimestampIsRegisteredLast() {
        existing("old", expiresIn = 60_000L)
        failing += "bad"
        add("old", "bad")
        assertEquals(listOf("register bad"), log)
    }

    @Test
    fun orderIsOtherwisePreserved() {
        previous["x"] = PreviousZone(true, null, null)
        previous["y"] = PreviousZone(true, null, null)
        add("x", "a", "y", "b")
        assertEquals(listOf("register a", "register b", "register x", "register y"), log)
    }

    @Test
    fun whenTheSecondUnrestorableZoneFailsTheFirstIsKeptRatherThanRemoved() {
        previous["x"] = PreviousZone(true, null, null)
        previous["y"] = PreviousZone(true, null, null)
        failing += "y"
        add("x", "a", "y")
        assertEquals(listOf("register a", "register x", "register y", "remove a"), log)
        assertEquals(listOf<String?>("y failed"), outcomes)
    }
}
