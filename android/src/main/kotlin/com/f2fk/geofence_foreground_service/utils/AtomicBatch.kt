package com.f2fk.geofence_foreground_service.utils

/**
 * Applies asynchronous steps one after another. If a step fails, the steps that already
 * succeeded are undone in reverse order before the failure is reported.
 */
object AtomicBatch {
    /**
     * [apply] reports null on success or the error on failure. [undo] is best effort and must
     * call its continuation whether or not it worked. [done] receives null when every item was
     * applied, otherwise the error of the item that failed. The failing item itself is undone
     * too when [mayHaveApplied] says its error leaves that open, as with a timeout.
     */
    fun <T, E : Any> run(
        items: List<T>,
        apply: (item: T, result: (E?) -> Unit) -> Unit,
        undo: (item: T, next: () -> Unit) -> Unit,
        mayHaveApplied: (error: E) -> Boolean = { false },
        done: (E?) -> Unit
    ) {
        fun rollBack(index: Int, error: E) {
            if (index < 0) done(error) else undo(items[index]) { rollBack(index - 1, error) }
        }

        fun applyAt(index: Int) {
            if (index >= items.size) {
                done(null)
                return
            }
            apply(items[index]) { error ->
                when {
                    error == null -> applyAt(index + 1)
                    mayHaveApplied(error) -> rollBack(index, error)
                    else -> rollBack(index - 1, error)
                }
            }
        }

        applyAt(0)
    }
}
