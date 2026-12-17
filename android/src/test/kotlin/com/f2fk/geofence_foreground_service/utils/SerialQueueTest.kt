package com.f2fk.geofence_foreground_service.utils

import org.junit.Assert.assertEquals
import org.junit.Test

class SerialQueueTest {
    private val queue = SerialQueue()
    private val log = mutableListOf<String>()
    private val running = mutableMapOf<String, () -> Unit>()

    private fun submit(name: String) = queue.run { done ->
        log += name
        running[name] = done
    }

    private fun finish(name: String) = running.getValue(name)()

    @Test
    fun anIdleQueueRunsATaskImmediately() {
        submit("a")
        assertEquals(listOf("a"), log)
    }

    @Test
    fun aTaskWaitsForTheOneBeforeItToFinish() {
        submit("a")
        submit("b")
        assertEquals(listOf("a"), log)
        finish("a")
        assertEquals(listOf("a", "b"), log)
    }

    @Test
    fun tasksRunInSubmissionOrder() {
        listOf("a", "b", "c").forEach(::submit)
        finish("a")
        finish("b")
        assertEquals(listOf("a", "b", "c"), log)
    }

    @Test
    fun finishingTwiceDoesNotReleaseTheNextTask() {
        listOf("a", "b", "c").forEach(::submit)
        finish("a")
        finish("a")
        assertEquals(listOf("a", "b"), log)
    }

    @Test
    fun theQueueIsUsableAgainAfterItDrains() {
        submit("a")
        finish("a")
        submit("b")
        assertEquals(listOf("a", "b"), log)
    }

    @Test
    fun aTaskThatFinishesSynchronouslyDoesNotBlockTheQueue() {
        queue.run { done -> done() }
        submit("a")
        assertEquals(listOf("a"), log)
    }
}
