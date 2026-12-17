package com.f2fk.geofence_foreground_service

import com.f2fk.geofence_foreground_service.GeofenceRegistrar.Restoring
import com.f2fk.geofence_foreground_service.GeofenceRegistrar.initialTriggerFor
import org.junit.Assert.assertEquals
import org.junit.Test

class InitialTriggerTest {
    @Test
    fun aNormalRegistrationUsesTheZonesTrigger() {
        assertEquals(3, initialTriggerFor(3, restoring = null))
        assertEquals(null, initialTriggerFor(null, restoring = null))
    }

    @Test
    fun aRestoreAfterARebootStillUsesTheZonesTrigger() {
        assertEquals(3, initialTriggerFor(3, Restoring.afterReboot(null, null)))
        assertEquals(3, initialTriggerFor(3, Restoring.afterReboot(15_000, 1_000)))
        assertEquals(null, initialTriggerFor(null, Restoring.afterReboot(null, null)))
    }

    @Test
    fun aRestoreAfterAFailedBatchFiresNothing() {
        assertEquals(0, initialTriggerFor(3, Restoring.afterFailedBatch(null, null)))
        assertEquals(0, initialTriggerFor(3, Restoring.afterFailedBatch(15_000, 1_000)))
        assertEquals(0, initialTriggerFor(null, Restoring.afterFailedBatch(null, null)))
    }
}
