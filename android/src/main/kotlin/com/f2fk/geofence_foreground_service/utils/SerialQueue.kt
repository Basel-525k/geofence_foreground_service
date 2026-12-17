package com.f2fk.geofence_foreground_service.utils

/**
 * Runs asynchronous tasks one at a time, in the order they were submitted. A task owns the queue
 * until it calls its `done`. Main thread only.
 */
class SerialQueue {
    private val waiting = ArrayDeque<(done: () -> Unit) -> Unit>()
    private var busy = false

    fun run(task: (done: () -> Unit) -> Unit) {
        waiting.addLast(task)
        if (!busy) startNext()
    }

    private fun startNext() {
        val task = waiting.removeFirstOrNull()
        busy = task != null
        if (task == null) return

        var finished = false
        task {
            if (!finished) {
                finished = true
                startNext()
            }
        }
    }
}
