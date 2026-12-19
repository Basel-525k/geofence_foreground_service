package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.CoordinateMessage
import com.f2fk.geofence_foreground_service.LocationUpdateModeMessage
import com.f2fk.geofence_foreground_service.NotificationIconMessage
import com.f2fk.geofence_foreground_service.ZoneMessage
import com.f2fk.geofence_foreground_service.models.Zone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** A message must give the same [Zone] that the map the method channel carried gave. */
class MessageMappersTest {
    private fun assertSameZone(expected: Zone, actual: Zone) {
        // `toJson()` is also what gets persisted, so equal JSON means equal behavior on restore.
        assertEquals(expected.toJson().toString(), actual.toJson().toString())
        assertEquals(ZoneCodec.encode(expected), ZoneCodec.encode(actual))
    }

    @Test
    fun aZoneWithEveryFieldMatchesTheMethodChannelZone() {
        val message = ZoneMessage(
            id = "full",
            radius = 75.5,
            coordinates = listOf(CoordinateMessage(1.5, 2.5), CoordinateMessage(-3.25, 4.0)),
            notificationResponsivenessMs = 3000,
            triggers = listOf(2, 4),
            expirationDurationMs = 60_000,
            dwellLoiteringDelayMs = 30_000,
            polygonMarginMeters = 12.5,
            initialTrigger = 3,
            repeatInitialTrigger = true,
        )
        val fromChannel = Zone.fromJson(
            mapOf(
                "id" to "full",
                "radius" to 75.5,
                "coordinates" to listOf(
                    mapOf("latitude" to 1.5, "longitude" to 2.5),
                    mapOf("latitude" to -3.25, "longitude" to 4.0),
                ),
                "notification_responsiveness_ms" to 3000,
                "fence_triggers" to listOf(2, 4),
                "fence_expiration_duration" to 60_000,
                "fence_dwell_loitering_delay" to 30_000,
                "polygon_margin_m" to 12.5,
                "fence_initial_trigger" to 3,
            )
        )

        val zone = message.toZone()

        assertSameZone(fromChannel, zone)
        assertEquals(2 or 4, zone.triggers)
        assertEquals(60_000L, zone.expirationDuration)
        assertEquals(30_000, zone.dwellLoiteringDelay)
        assertEquals(3, zone.initialTrigger)
        assertEquals(true, zone.repeatInitialTrigger)
        // Stored without it: a restore must not repeat anything.
        assertEquals(false, ZoneCodec.decode(ZoneCodec.encode(zone)).repeatInitialTrigger)
    }

    @Test
    fun aZoneWithoutOptionalFieldsMatchesTheMethodChannelZone() {
        val message = ZoneMessage(
            id = "min",
            radius = 100.0,
            coordinates = listOf(CoordinateMessage(10.0, 20.0)),
            triggers = listOf(1, 2, 4),
            polygonMarginMeters = 0.0,
            initialTrigger = 1,
            repeatInitialTrigger = false,
        )
        val fromChannel = Zone.fromJson(
            mapOf(
                "id" to "min",
                "radius" to 100.0,
                "coordinates" to listOf(mapOf("latitude" to 10.0, "longitude" to 20.0)),
                "fence_triggers" to listOf(1, 2, 4),
                "polygon_margin_m" to 0.0,
                "fence_initial_trigger" to 1,
            )
        )

        val zone = message.toZone()

        assertSameZone(fromChannel, zone)
        assertNull(zone.notificationResponsivenessMs)
        assertNull(zone.expirationDuration)
        assertNull(zone.dwellLoiteringDelay)
    }

    @Test
    fun anUnknownTriggerIsFoldedInAsBefore() {
        val message = ZoneMessage(
            id = "u",
            radius = 10.0,
            coordinates = listOf(CoordinateMessage(1.0, 2.0)),
            triggers = listOf(-1),
            polygonMarginMeters = 0.0,
            initialTrigger = -1,
            repeatInitialTrigger = false,
        )
        val fromChannel = Zone.fromJson(
            mapOf(
                "id" to "u",
                "radius" to 10.0,
                "coordinates" to listOf(mapOf("latitude" to 1.0, "longitude" to 2.0)),
                "fence_triggers" to listOf(-1),
                "polygon_margin_m" to 0.0,
                "fence_initial_trigger" to -1,
            )
        )

        assertSameZone(fromChannel, message.toZone())
    }

    @Test
    fun locationUpdateModesKeepTheirStoredNames() {
        assertEquals("highAccuracy", LocationUpdateModeMessage.HIGH_ACCURACY.wireName)
        assertEquals("balanced", LocationUpdateModeMessage.BALANCED.wireName)
        assertEquals("off", LocationUpdateModeMessage.OFF.wireName)
    }

    @Test
    fun notificationIconKeepsEveryField() {
        val icon = NotificationIconMessage("mipmap", "ic", "launcher", "1,2,3").toNotificationIconData()

        assertEquals("mipmap", icon.resType)
        assertEquals("ic", icon.resPrefix)
        assertEquals("launcher", icon.name)
        assertEquals("1,2,3", icon.backgroundColorRgb)
    }

    @Test
    fun notificationIconKeepsAMissingBackgroundColor() {
        val icon = NotificationIconMessage("drawable", "img", "bell", null).toNotificationIconData()

        assertEquals(null, icon.backgroundColorRgb)
    }
}
