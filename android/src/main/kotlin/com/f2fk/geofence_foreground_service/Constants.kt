package com.f2fk.geofence_foreground_service

class Constants {
    companion object {
        const val id: String = "id"
        const val radius: String = "radius"
        const val coordinates: String = "coordinates"
        const val latitude: String = "latitude"
        const val longitude: String = "longitude"
        const val notificationResponsivenessMs: String = "notification_responsiveness_ms"
        const val fenceTriggers: String = "fence_triggers"
        const val fenceExpirationDuration: String = "fence_expiration_duration"
        const val dwellLoiteringDelay: String = "fence_dwell_loitering_delay"
        const val initialTrigger: String = "fence_initial_trigger"
        const val polygonMarginMeters: String = "polygon_margin_m"

        const val geofenceAction: String = "geofence_action"

        const val appIcon: String = "app_icon"
        const val channelId: String = "channel_id"
        const val contentTitle: String = "content_title"
        const val contentText: String = "content_text"
        const val serviceId: String = "service_id"

        const val bgTaskUniqueName: String = "GeofenceForegroundServiceTask"

        const val sharedPrefs: String = "shared_prefs"
    }
}