package com.f2fk.geofence_foreground_service_example

import androidx.test.platform.app.InstrumentationRegistry
import com.f2fk.geofence_foreground_service.GeofenceCalls
import com.f2fk.geofence_foreground_service.GeofenceForegroundServicePlugin
import com.f2fk.geofence_foreground_service.GeofenceRegistrar
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.ZoneCodec
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A Play services call that never answers, or answers too late. Calls are held back through
 * [GeofenceCalls.holdForTesting] and otherwise run against the real geofencing client.
 */
class GeofenceTimeoutTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private lateinit var engine: FlutterEngine
    private lateinit var plugin: GeofenceForegroundServicePlugin

    private val prefs
        get() = context.getSharedPreferences("geofence_foreground_service_plugin", 0)

    @Before
    fun setUp() {
        listOf("ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION", "ACCESS_BACKGROUND_LOCATION").forEach {
            instrumentation.uiAutomation.grantRuntimePermission(context.packageName, "android.permission.$it")
        }
        instrumentation.runOnMainSync {
            engine = FlutterEngine(context)
            plugin = engine.plugins.get(GeofenceForegroundServicePlugin::class.java)
                as GeofenceForegroundServicePlugin
        }
        prefs.edit().clear().commit()
        SharedPreferenceHelper.saveCallbackDispatcherHandleKey(context, 1L)
        GeofenceCalls.timeoutMs = 2_000L
    }

    @After
    fun tearDown() {
        GeofenceRegistrar.failRegistrationForTesting = null
        GeofenceCalls.holdForTesting = null
        GeofenceCalls.timeoutMs = 30_000L
        call("removeAllGeoFences", null)
        prefs.edit().clear().commit()
        instrumentation.runOnMainSync { engine.destroy() }
    }

    private fun call(method: String, args: Any?): String {
        val latch = CountDownLatch(1)
        var answer = "no answer"
        instrumentation.runOnMainSync {
            plugin.onMethodCall(MethodCall(method, args), object : MethodChannel.Result {
                override fun success(result: Any?) {
                    answer = "ok:$result"
                    latch.countDown()
                }

                override fun error(code: String, message: String?, details: Any?) {
                    // A real channel encodes the error; details the codec cannot write make it throw.
                    answer = try {
                        StandardMethodCodec.INSTANCE.encodeErrorEnvelope(code, message, details)
                        "error:$code"
                    } catch (e: IllegalArgumentException) {
                        "unencodable error:$code (${e.message})"
                    }
                    latch.countDown()
                }

                override fun notImplemented() {
                    answer = "notImplemented"
                    latch.countDown()
                }
            })
        }
        assertTrue("$method did not answer", latch.await(30, TimeUnit.SECONDS))
        return answer
    }

    private fun zone(
        id: String,
        radius: Double,
        triggers: List<Int> = listOf(1, 2),
        expiresInMs: Long? = null,
    ) = mapOf(
        "id" to id,
        "radius" to radius,
        "coordinates" to listOf(mapOf("latitude" to 10.0, "longitude" to 10.0)),
        "fence_triggers" to triggers,
        "fence_initial_trigger" to 1,
        "fence_expiration_duration" to expiresInMs,
    )

    // No triggers: passes argument parsing and is rejected when the geofence is built.
    private val invalid = zone("invalid", 300.0, triggers = emptyList())

    // A valid zone that Play services will refuse, once [rejectFromNowOn] has been called.
    private val rejected = zone("rejected", 300.0)

    private fun rejectFromNowOn() {
        GeofenceRegistrar.failRegistrationForTesting = { it == "rejected" }
    }

    private fun add(zone: Map<String, Any?>) = assertEquals("ok:true", call("addGeofence", zone))

    private fun batch(vararg zones: Map<String, Any?>) =
        call("addGeoFences", mapOf("zones" to zones.toList()))

    private fun storedRadii() = SharedPreferenceHelper.getStoredZones(context)
        .mapValues { ZoneCodec.decode(it.value).radius }

    private fun registeredIds() = SharedPreferenceHelper.getRegisteredGeofenceZoneIds(context)

    private val held = mutableListOf<() -> Unit>()

    /** Holds back the next call of this kind that involves [zoneId]. Later ones go through. */
    private fun holdNext(operation: String, zoneId: String) {
        GeofenceCalls.holdForTesting = { op, ids, send ->
            val match = held.isEmpty() && op == operation && zoneId in ids
            if (match) held += send
            match
        }
    }

    private fun answerLate() {
        assertEquals("expected exactly one held call", 1, held.size)
        instrumentation.runOnMainSync { held.single()() }
        Thread.sleep(2_500)
    }

    @Test
    fun anAddThatNeverAnswersReportsATimeout() {
        holdNext(GeofenceCalls.ADD, "A")
        assertEquals("error:timeout", call("addGeofence", zone("A", 100.0)))
    }

    @Test
    fun removeAllStillWorksBehindAnAddThatNeverAnswers() {
        add(zone("B", 200.0))
        holdNext(GeofenceCalls.ADD, "A")
        instrumentation.runOnMainSync {
            plugin.onMethodCall(MethodCall("addGeofence", zone("A", 100.0)), object : MethodChannel.Result {
                override fun success(result: Any?) {}
                override fun error(code: String, message: String?, details: Any?) {}
                override fun notImplemented() {}
            })
        }
        assertEquals("ok:true", call("removeAllGeoFences", null))
        assertEquals(emptySet<String>(), registeredIds())
    }

    @Test
    fun aRemoveThatNeverAnswersReportsATimeoutAndFreesTheQueue() {
        add(zone("A", 100.0))
        holdNext(GeofenceCalls.REMOVE, "A")
        assertEquals("error:timeout", call("removeGeofence", mapOf("zone_id" to "A")))
        add(zone("B", 200.0))
        assertEquals(setOf("A", "B"), registeredIds())
    }

    @Test
    fun aRemoveAllThatNeverAnswersReportsATimeout() {
        add(zone("A", 100.0))
        holdNext(GeofenceCalls.REMOVE, "A")
        assertEquals("error:timeout", call("removeAllGeoFences", null))
    }

    @Test
    fun aBatchIsRolledBackWhenOneOfItsZonesNeverAnswers() {
        holdNext(GeofenceCalls.ADD, "B")
        assertEquals("error:timeout", batch(zone("A", 100.0), zone("B", 200.0)))
        assertEquals(emptyMap<String, Float>(), storedRadii())
        assertEquals(emptySet<String>(), registeredIds())
    }

    @Test
    fun aLateAddIsRecordedWhenNothingHappenedSince() {
        holdNext(GeofenceCalls.ADD, "A")
        assertEquals("error:timeout", call("addGeofence", zone("A", 100.0)))
        answerLate()
        assertEquals(mapOf("A" to 100f), storedRadii())
        assertEquals(setOf("A"), registeredIds())
    }

    @Test
    fun aLateAddDoesNotUndoARemoveThatFollowedIt() {
        holdNext(GeofenceCalls.ADD, "A")
        assertEquals("error:timeout", call("addGeofence", zone("A", 100.0)))
        assertEquals("ok:true", call("removeGeofence", mapOf("zone_id" to "A")))
        answerLate()
        assertEquals(emptyMap<String, Float>(), storedRadii())
        assertEquals(emptySet<String>(), registeredIds())
    }

    @Test
    fun aLateAddDoesNotOverwriteANewerAddOfTheSameZone() {
        holdNext(GeofenceCalls.ADD, "A")
        assertEquals("error:timeout", call("addGeofence", zone("A", 100.0)))
        add(zone("A", 555.0))
        answerLate()
        assertEquals(mapOf("A" to 555f), storedRadii())
    }

    @Test
    fun aLateRemoveDoesNotForgetAZoneAddedAgainSince() {
        add(zone("A", 100.0))
        holdNext(GeofenceCalls.REMOVE, "A")
        assertEquals("error:timeout", call("removeGeofence", mapOf("zone_id" to "A")))
        add(zone("A", 555.0))
        answerLate()
        assertEquals(mapOf("A" to 555f), storedRadii())
        assertEquals(setOf("A"), registeredIds())
    }

    @Test
    fun aLateRemoveAllDoesNotForgetZonesAddedSince() {
        add(zone("A", 100.0))
        holdNext(GeofenceCalls.REMOVE, "A")
        assertEquals("error:timeout", call("removeAllGeoFences", null))
        add(zone("B", 200.0))
        answerLate()
        assertEquals(mapOf("B" to 200f), storedRadii())
        assertEquals(setOf("B"), registeredIds())
    }
}
