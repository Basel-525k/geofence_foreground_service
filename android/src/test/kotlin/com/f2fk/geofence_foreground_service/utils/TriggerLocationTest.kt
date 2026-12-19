package com.f2fk.geofence_foreground_service.utils

import androidx.work.Data
import com.f2fk.geofence_foreground_service.LocationMessage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TriggerLocationTest {
    /** Through the bytes WorkManager stores, as when the process dies before the worker runs. */
    private fun roundTrip(location: LocationMessage?): LocationMessage? {
        val data = Data.Builder().putString("other", "x").putTriggerLocation(location).build()
        return Data.fromByteArray(data.toByteArray()).getTriggerLocation()
    }

    @Test
    fun aLocationSurvivesWorkManager() {
        val location = LocationMessage(37.4219983, -122.084, 1_766_140_200_000, 12.5)
        assertEquals(location, roundTrip(location))
    }

    @Test
    fun anUnknownAccuracyStaysUnknown() {
        val location = LocationMessage(0.0, 0.0, 1, null)
        assertEquals(location, roundTrip(location))
    }

    @Test
    fun noLocationIsNull() {
        assertNull(roundTrip(null))
    }
}
