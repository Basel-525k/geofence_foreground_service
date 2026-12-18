package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.utils.RestoreMarker.Decision
import org.junit.Assert.assertEquals
import org.junit.Test

class RestoreMarkerTest {
    @Test
    fun sameBootAndInstallRestoresNothing() {
        assertEquals(Decision.NOTHING, RestoreMarker.decide("3:100", "3:100", restoreIfUnknown = true))
        assertEquals(Decision.NOTHING, RestoreMarker.decide("3:100", "3:100", restoreIfUnknown = false))
    }

    @Test
    fun aRebootOrAnUpdateRestores() {
        assertEquals(Decision.RESTORE, RestoreMarker.decide("3:100", "4:100", restoreIfUnknown = false))
        assertEquals(Decision.RESTORE, RestoreMarker.decide("3:100", "3:200", restoreIfUnknown = false))
        assertEquals(Decision.RESTORE, RestoreMarker.decide("3:100", "4:100", restoreIfUnknown = true))
    }

    @Test
    fun noMarkerOnlyRecordsWhenTheAppStarts() {
        // A fresh install, or the first start with a plugin version that has the marker.
        assertEquals(Decision.RECORD, RestoreMarker.decide(null, "3:100", restoreIfUnknown = false))
    }

    @Test
    fun noMarkerRestoresForTheReceiver() {
        // The broadcast itself says a reboot or an update happened.
        assertEquals(Decision.RESTORE, RestoreMarker.decide(null, "3:100", restoreIfUnknown = true))
    }
}
