package com.f2fk.geofence_foreground_service.utils

import com.f2fk.geofence_foreground_service.models.Zone

/** What the plugin knew about a zone id before a batch touched it. */
class PreviousZone(
    val wasRegistered: Boolean,
    val storedJson: String?,
    /** When the stored zone was registered, or null if it was saved by a version that did not record it. */
    val registeredAtMs: Long?
)

/** Registers a list of zones as a unit: if one fails, the ones before it are rolled back. */
object ZoneBatch {
    interface Backend<E : Any> {
        fun previous(zoneId: String): PreviousZone

        /** Reports what is wrong with a zone without registering anything, or null. */
        fun validate(zone: Zone): E?

        /** Registers a zone the caller asked for. Reports null on success. */
        fun register(zone: Zone, result: (E?) -> Unit)

        /** Whether a zone that failed with [error] might be registered anyway. */
        fun mayHaveRegistered(error: E): Boolean

        /**
         * Puts back a zone that was registered before the batch, without firing its initial
         * trigger. [expiresInMs] is the time it has left, or null if it never expires.
         */
        fun restore(zone: Zone, expiresInMs: Long?, registeredAtMs: Long?, next: () -> Unit)

        fun remove(zoneId: String, next: () -> Unit)
    }

    private sealed class Undo {
        object Remove : Undo()
        object Impossible : Undo()
        class Restore(val zone: Zone, val registeredAtMs: Long?) : Undo()
    }

    private fun undoFor(previous: PreviousZone): Undo {
        val json = previous.storedJson
            ?: return if (previous.wasRegistered) Undo.Impossible else Undo.Remove
        val zone = try {
            ZoneCodec.decode(json)
        } catch (e: Exception) {
            return Undo.Impossible
        }
        // Without the registration time there is no telling whether it has already expired.
        if (zone.expirationDuration.expires() && previous.registeredAtMs == null) return Undo.Impossible
        return Undo.Restore(zone, previous.registeredAtMs)
    }

    // A negative duration is Geofence.NEVER_EXPIRE.
    private fun Long?.expires() = this != null && this >= 0

    fun <E : Any> add(
        zones: List<Zone>,
        backend: Backend<E>,
        now: () -> Long,
        done: (E?) -> Unit
    ) {
        // Before touching anything: replacing a zone and putting it back again is not free. It
        // cancels an initial trigger that has not fired yet.
        for (zone in zones) {
            backend.validate(zone)?.let {
                done(it)
                return
            }
        }

        // Read before anything is registered, since registering overwrites it.
        val undos = zones.associate { it.zoneId to undoFor(backend.previous(it.zoneId)) }
        // For the same reason existing zones are replaced only after the new ones have been
        // added, and a replacement that cannot be undone goes last of all.
        val ordered = zones.sortedBy {
            when (undos.getValue(it.zoneId)) {
                Undo.Remove -> 0
                is Undo.Restore -> 1
                Undo.Impossible -> 2
            }
        }

        AtomicBatch.run<Zone, E>(
            ordered,
            apply = backend::register,
            mayHaveApplied = backend::mayHaveRegistered,
            undo = { zone, next ->
                when (val undo = undos.getValue(zone.zoneId)) {
                    Undo.Remove -> backend.remove(zone.zoneId, next)
                    // Only reachable with several such zones in one batch. Keeping the
                    // replacement is better than leaving the id with no geofence at all.
                    Undo.Impossible -> next()
                    is Undo.Restore -> {
                        val duration = undo.zone.expirationDuration
                        val registeredAt = undo.registeredAtMs
                        if (duration == null || duration < 0 || registeredAt == null) {
                            backend.restore(undo.zone, null, registeredAt, next)
                        } else {
                            val left = timeLeftMs(duration, registeredAt, now())
                            if (left > 0) {
                                backend.restore(undo.zone, left, registeredAt, next)
                            } else {
                                backend.remove(zone.zoneId, next)
                            }
                        }
                    }
                }
            },
            done = done
        )
    }
}
