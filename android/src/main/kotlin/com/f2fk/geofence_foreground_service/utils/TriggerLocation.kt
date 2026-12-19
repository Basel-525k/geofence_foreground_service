package com.f2fk.geofence_foreground_service.utils

import androidx.work.Data
import com.f2fk.geofence_foreground_service.LocationMessage

private const val LATITUDE = "ps.byshy.geofence.LOCATION_LATITUDE"
private const val LONGITUDE = "ps.byshy.geofence.LOCATION_LONGITUDE"
private const val TIMESTAMP = "ps.byshy.geofence.LOCATION_TIMESTAMP"
private const val ACCURACY = "ps.byshy.geofence.LOCATION_ACCURACY"

/** Carries the location of a transition through WorkManager to the worker that reports it. */
fun Data.Builder.putTriggerLocation(location: LocationMessage?): Data.Builder {
    if (location == null) return this
    putDouble(LATITUDE, location.latitude)
    putDouble(LONGITUDE, location.longitude)
    putLong(TIMESTAMP, location.timestampMs)
    location.accuracyMeters?.let { putDouble(ACCURACY, it) }
    return this
}

/** The location put by [putTriggerLocation], or null if there was none. */
fun Data.getTriggerLocation(): LocationMessage? {
    if (!hasKeyWithValueOfType(LATITUDE, Double::class.javaObjectType) ||
        !hasKeyWithValueOfType(LONGITUDE, Double::class.javaObjectType)
    ) {
        return null
    }
    return LocationMessage(
        latitude = getDouble(LATITUDE, 0.0),
        longitude = getDouble(LONGITUDE, 0.0),
        timestampMs = getLong(TIMESTAMP, 0),
        accuracyMeters = if (hasKeyWithValueOfType(ACCURACY, Double::class.javaObjectType)) {
            getDouble(ACCURACY, 0.0)
        } else {
            null
        }
    )
}
