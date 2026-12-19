package com.f2fk.geofence_foreground_service

import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.VisibleForTesting
import com.f2fk.geofence_foreground_service.utils.SerialQueue
import com.google.android.gms.tasks.Task

/**
 * Every call that adds or removes geofences in Play services goes through here. Main thread only.
 *
 * Zone changes are serialized, so a call that never answered would hold up every later one. A call
 * that takes longer than [timeoutMs] is therefore reported as a [TimeoutError]. It cannot be
 * cancelled and may still succeed afterwards; a late success is recorded only for the zone ids that
 * no newer call has touched.
 */
object GeofenceCalls {
    const val ADD = "add"
    const val REMOVE = "remove"
    const val ERROR_TIMEOUT = "timeout"

    class TimeoutError(timeoutMs: Long) :
        Exception("Google Play services did not answer within $timeoutMs ms")

    /**
     * Changes of the zones, shared by every engine in the process and by [GeofenceRestorer].
     * Without it an add or a remove can land in the middle of a batch or a restore, which then
     * undoes a call that reported success.
     */
    internal val zoneChanges = SerialQueue()

    private var lastToken = 0L
    private val lastTokenByZoneId = mutableMapOf<String, Long>()
    private val handler by lazy { Handler(Looper.getMainLooper()) }

    @VisibleForTesting
    var timeoutMs = 30_000L

    /**
     * Lets a test hold a call back. Returning true means the test took the call over; it is not
     * sent until the test invokes `send`.
     */
    @VisibleForTesting
    var holdForTesting: ((operation: String, zoneIds: List<String>, send: () -> Unit) -> Boolean)? = null

    fun run(
        operation: String,
        zoneIds: List<String>,
        start: () -> Task<Void>,
        commit: (zoneIds: List<String>) -> Unit,
        done: (error: Exception?) -> Unit
    ) {
        val token = ++lastToken
        zoneIds.forEach { lastTokenByZoneId[it] = token }

        var answered = false
        val timeout = Runnable {
            answered = true
            done(TimeoutError(timeoutMs))
        }
        handler.postDelayed(timeout, timeoutMs)

        val send = {
            start()
                .addOnSuccessListener {
                    if (!answered) {
                        answered = true
                        handler.removeCallbacks(timeout)
                        commit(zoneIds)
                        done(null)
                    } else {
                        val untouched = zoneIds.filter { lastTokenByZoneId[it] == token }
                        Log.w("GeofenceService", "Late $operation for $zoneIds, recording $untouched")
                        if (untouched.isNotEmpty()) commit(untouched)
                    }
                }
                .addOnFailureListener {
                    if (!answered) {
                        answered = true
                        handler.removeCallbacks(timeout)
                        done(it)
                    }
                }
            Unit
        }
        if (holdForTesting?.invoke(operation, zoneIds, send) != true) send()
    }
}
