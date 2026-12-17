package com.f2fk.geofence_foreground_service_example

import android.Manifest
import android.content.Context
import android.content.SharedPreferences
import android.os.ParcelFileDescriptor
import androidx.test.platform.app.InstrumentationRegistry
import com.f2fk.geofence_foreground_service.GeofenceRegistrar
import com.f2fk.geofence_foreground_service.GeofenceRestorer
import com.f2fk.geofence_foreground_service.models.Zone
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.google.android.gms.location.LocationServices
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.tasks.Tasks
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Runs [GeofenceRestorer] against the real Play services geofencing client, so it needs a device
 * or emulator with Google Play services. Permissions are granted and location is switched on by
 * the test itself.
 */
class GeofenceRestorerTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context: Context
        get() = instrumentation.targetContext
    private val prefs: SharedPreferences
        get() = context.getSharedPreferences("geofence_foreground_service_plugin", Context.MODE_PRIVATE)

    @Before
    fun setUp() {
        val automation = instrumentation.uiAutomation
        listOf(
            Manifest.permission.ACCESS_COARSE_LOCATION,
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_BACKGROUND_LOCATION,
        ).forEach { automation.grantRuntimePermission(context.packageName, it) }
        ParcelFileDescriptor.AutoCloseInputStream(
            automation.executeShellCommand("cmd location set-location-enabled true")
        ).use { it.readBytes() }

        prefs.edit().clear().commit()
        SharedPreferenceHelper.saveCallbackDispatcherHandleKey(context, 1L)
    }

    @After
    fun tearDown() {
        Tasks.await(
            LocationServices.getGeofencingClient(context).removeGeofences(listOf(ZONE_ID)),
            10, TimeUnit.SECONDS
        )
        prefs.edit().clear().commit()
    }

    @Test
    fun registeringRecordsTheRegistrationTime() {
        val before = System.currentTimeMillis()
        register(HOUR_MS)
        assertTrue(registeredAt() in before..System.currentTimeMillis())
    }

    @Test
    fun anExpiredZoneIsRemovedInsteadOfRestored() {
        register(2_000)
        Thread.sleep(3_500)

        restore()

        assertFalse(isStored())
        assertFalse(ZONE_ID in SharedPreferenceHelper.getRegisteredGeofenceZoneIds(context))
        assertFalse(prefs.contains(REGISTERED_AT_KEY))
        assertFalse(prefs.contains("request_code_$ZONE_ID"))
    }

    @Test
    fun aPartlyElapsedZoneKeepsItsOriginalRegistrationTime() {
        register(HOUR_MS)
        val original = System.currentTimeMillis() - HOUR_MS / 2
        prefs.edit().putLong(REGISTERED_AT_KEY, original).commit()

        restore()

        assertTrue(isStored())
        assertEquals(original, registeredAt())
    }

    @Test
    fun aZoneThatNeverExpiresIsRestoredHoweverOldItIs() {
        register(null)
        prefs.edit().putLong(REGISTERED_AT_KEY, 1L).commit()

        restore()

        assertTrue(isStored())
        assertEquals(1L, registeredAt())
    }

    @Test
    fun aZoneStoredWithoutARegistrationTimeStartsItsClockAtTheFirstRestore() {
        register(HOUR_MS)
        prefs.edit().remove(REGISTERED_AT_KEY).commit()

        val before = System.currentTimeMillis()
        restore()
        val stamped = registeredAt()
        assertTrue(isStored())
        assertTrue(stamped in before..System.currentTimeMillis())

        restore()
        assertEquals("a second restore must not restart the clock", stamped, registeredAt())
    }

    private fun register(expirationDuration: Long?) {
        val zone = Zone(
            ZONE_ID, 200f, arrayListOf(LatLng(37.422, -122.084)), null, 3,
            expirationDuration, null, 0
        )
        val done = CountDownLatch(1)
        var failure: String? = null
        instrumentation.runOnMainSync {
            GeofenceRegistrar.register(context, zone) { success, code, message, _ ->
                if (!success) failure = "$code: $message"
                done.countDown()
            }
        }
        assertTrue("registration did not complete", done.await(15, TimeUnit.SECONDS))
        assertEquals(null, failure)
    }

    private fun restore() {
        val done = CountDownLatch(1)
        val startedAt = System.currentTimeMillis()
        instrumentation.runOnMainSync { GeofenceRestorer.restore(context) { done.countDown() } }
        assertTrue("restore did not complete", done.await(15, TimeUnit.SECONDS))
        // The restorer also completes on its 8s timeout; that would prove nothing.
        assertTrue("restore timed out", System.currentTimeMillis() - startedAt < 7_500)
    }

    private fun isStored() = ZONE_ID in SharedPreferenceHelper.getStoredZones(context)

    private fun registeredAt() = prefs.getLong(REGISTERED_AT_KEY, -1L)

    private companion object {
        const val ZONE_ID = "restorer-test-zone"
        const val REGISTERED_AT_KEY = "registered_at_$ZONE_ID"
        const val HOUR_MS = 3_600_000L
    }
}
