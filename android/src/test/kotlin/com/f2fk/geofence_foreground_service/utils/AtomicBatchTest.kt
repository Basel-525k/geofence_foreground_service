package com.f2fk.geofence_foreground_service.utils

import org.junit.Assert.assertEquals
import org.junit.Test

class AtomicBatchTest {
    private val log = mutableListOf<String>()
    private val outcomes = mutableListOf<String?>()

    private fun run(items: List<String>, failing: String? = null) = AtomicBatch.run<String, String>(
        items,
        apply = { item, result ->
            log += "apply $item"
            result(if (item == failing) "$item failed" else null)
        },
        undo = { item, next ->
            log += "undo $item"
            next()
        },
        done = { outcomes += it },
    )

    @Test
    fun emptyBatchSucceeds() {
        run(emptyList())
        assertEquals(listOf<String?>(null), outcomes)
    }

    @Test
    fun allItemsAppliedInOrder() {
        run(listOf("a", "b", "c"))
        assertEquals(listOf("apply a", "apply b", "apply c"), log)
        assertEquals(listOf<String?>(null), outcomes)
    }

    @Test
    fun firstItemFailingUndoesNothing() {
        run(listOf("a", "b"), failing = "a")
        assertEquals(listOf("apply a"), log)
        assertEquals(listOf<String?>("a failed"), outcomes)
    }

    @Test
    fun failureUndoesEarlierItemsInReverseAndSkipsLaterOnes() {
        run(listOf("a", "b", "c", "d"), failing = "c")
        assertEquals(listOf("apply a", "apply b", "apply c", "undo b", "undo a"), log)
        assertEquals(listOf<String?>("c failed"), outcomes)
    }

    @Test
    fun failureIsNotReportedUntilTheRollbackFinishes() {
        var finishUndo: (() -> Unit)? = null
        AtomicBatch.run<String, String>(
            listOf("a", "b"),
            apply = { item, result -> result(if (item == "b") "b failed" else null) },
            undo = { _, next -> finishUndo = next },
            done = { outcomes += it },
        )
        assertEquals(emptyList<String?>(), outcomes)
        finishUndo!!()
        assertEquals(listOf<String?>("b failed"), outcomes)
    }

    @Test
    fun theFailingItemIsUndoneFirstWhenItMayHaveBeenApplied() {
        val undone = mutableListOf<String>()
        AtomicBatch.run<String, String>(
            listOf("a", "b", "c"),
            apply = { item, result -> result(if (item == "b") "timeout" else null) },
            undo = { item, next -> undone += item; next() },
            mayHaveApplied = { it == "timeout" },
            done = {}
        )
        assertEquals(listOf("b", "a"), undone)
    }
}
