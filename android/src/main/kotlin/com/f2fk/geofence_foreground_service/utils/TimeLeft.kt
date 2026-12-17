package com.f2fk.geofence_foreground_service.utils

/**
 * How much of [durationMs] remains for a zone registered at [registeredAtMs]; zero or less once it
 * has expired. Wall clock, since it has to survive a reboot. If the clock was set back, the zone
 * gets at most its full duration.
 */
internal fun timeLeftMs(durationMs: Long, registeredAtMs: Long, nowMs: Long): Long =
    durationMs - (nowMs - registeredAtMs).coerceAtLeast(0)
