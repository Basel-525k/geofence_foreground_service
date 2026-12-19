package com.f2fk.geofence_foreground_service.utils

import org.junit.Assert.assertEquals
import org.junit.Test

class UpdateSettlingTest {
    private val updatedAt = 1_000_000L

    @Test
    fun waitsForWhatIsLeftAfterAnUpdate() {
        assertEquals(UPDATE_SETTLE_MS, updateSettleLeftMs(updatedAt, updatedAt))
        assertEquals(UPDATE_SETTLE_MS - 1_200, updateSettleLeftMs(updatedAt, updatedAt + 1_200))
    }

    @Test
    fun doesNotWaitLongAfterAnUpdate() {
        assertEquals(0L, updateSettleLeftMs(updatedAt, updatedAt + UPDATE_SETTLE_MS))
        assertEquals(0L, updateSettleLeftMs(updatedAt, updatedAt + 86_400_000))
    }

    @Test
    fun doesNotWaitWhenTheUpdateTimeIsUnknown() {
        assertEquals(0L, updateSettleLeftMs(-1L, updatedAt))
    }

    @Test
    fun aClockSetBackWaitsNoLongerThanTheFullTime() {
        assertEquals(UPDATE_SETTLE_MS, updateSettleLeftMs(updatedAt, updatedAt - 86_400_000))
    }
}
