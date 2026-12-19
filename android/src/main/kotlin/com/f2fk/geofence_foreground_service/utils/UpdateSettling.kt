package com.f2fk.geofence_foreground_service.utils

/**
 * How long to wait before registering zones after an update of the app.
 *
 * Play services drops everything it holds for the app (geofences and location requests) when it
 * processes the update, and that can happen after the app got `MY_PACKAGE_REPLACED`: zones
 * registered in between are accepted and then dropped without any error. It was seen 0.25 s late.
 * Android limits how long the broadcast may take and how long after it the service may start, so
 * this cannot be much longer.
 */
internal const val UPDATE_SETTLE_MS = 5_000L

/** What is left of [UPDATE_SETTLE_MS] for an app updated at [updatedAtMs]. Wall clock. */
internal fun updateSettleLeftMs(updatedAtMs: Long, nowMs: Long): Long =
    timeLeftMs(UPDATE_SETTLE_MS, updatedAtMs, nowMs).coerceAtLeast(0)
