package com.f2fk.geofence_foreground_service.utils

import androidx.work.WorkInfo.State
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HandlerWorkTest {
    @Test
    fun nothingIsUnderwayWithoutUnfinishedWork() {
        assertFalse(HandlerWork.isUnderway(emptyList()))
        assertFalse(
            HandlerWork.isUnderway(
                listOf(State.SUCCEEDED to 1, State.FAILED to 1, State.CANCELLED to 0)
            )
        )
    }

    @Test
    fun runningAndNewWorkIsUnderway() {
        assertTrue(HandlerWork.isUnderway(listOf(State.SUCCEEDED to 1, State.RUNNING to 1)))
        assertTrue(HandlerWork.isUnderway(listOf(State.RUNNING to 3, State.BLOCKED to 0)))
        assertTrue(HandlerWork.isUnderway(listOf(State.ENQUEUED to 0)))
    }

    @Test
    fun workWaitingForARetryIsNotUnderway() {
        assertFalse(HandlerWork.isUnderway(listOf(State.ENQUEUED to 1, State.BLOCKED to 0)))
    }
}
