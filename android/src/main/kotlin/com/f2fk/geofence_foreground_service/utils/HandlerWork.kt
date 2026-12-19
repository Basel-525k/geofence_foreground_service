package com.f2fk.geofence_foreground_service.utils

import androidx.work.WorkInfo

object HandlerWork {
    /**
     * Whether a handler is running or about to run, given the state and the run attempt count of
     * each queued event. One that waits to be tried again after it returned false does not count,
     * nor do the events blocked behind it: that can take minutes to hours.
     */
    fun isUnderway(work: List<Pair<WorkInfo.State, Int>>): Boolean = work.any { (state, attempts) ->
        state == WorkInfo.State.RUNNING || (state == WorkInfo.State.ENQUEUED && attempts == 0)
    }
}
