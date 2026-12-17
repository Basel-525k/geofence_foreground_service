package com.f2fk.geofence_foreground_service_example

import androidx.test.platform.app.InstrumentationRegistry
import com.f2fk.geofence_foreground_service.GeofenceForegroundServicePlugin
import com.f2fk.geofence_foreground_service.GeofenceRegistrar
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.ZoneCodec
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Exercises batch registration and removal against the real Play services geofencing client.
 * Needs a device or emulator with Google APIs and location turned on.
 */
class GeofenceBatchRollbackTest {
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
    }

    @After
    fun tearDown() {
        GeofenceRegistrar.failRegistrationForTesting = null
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
                    answer = "error:$code"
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

    @Test
    fun successfulBatchRegistersEveryZone() {
        assertEquals("ok:true", batch(zone("A", 100.0), zone("B", 200.0)))
        assertEquals(mapOf("A" to 100f, "B" to 200f), storedRadii())
        assertEquals(setOf("A", "B"), registeredIds())
    }

    @Test
    fun failedBatchRemovesTheZonesItAdded() {
        rejectFromNowOn()
        assertEquals("error:525601", batch(zone("A", 100.0), zone("B", 200.0), rejected))
        assertEquals(emptyMap<String, Float>(), storedRadii())
        assertEquals(emptySet<String>(), registeredIds())
    }

    @Test
    fun failedBatchRestoresAZoneItReplaced() {
        add(zone("A", 100.0))
        add(rejected)
        rejectFromNowOn()
        assertEquals("error:525601", batch(zone("A", 999.0), zone("B", 200.0), rejected))
        assertEquals(mapOf("A" to 100f, "rejected" to 300f), storedRadii())
        assertEquals(setOf("A", "rejected"), registeredIds())
    }

    @Test
    fun aBatchWithAnInvalidZoneRegistersNothing() {
        add(zone("A", 100.0))
        assertEquals("error:invalid_zone", batch(zone("A", 999.0), zone("B", 200.0), invalid))
        assertEquals(mapOf("A" to 100f), storedRadii())
        assertEquals(setOf("A"), registeredIds())
    }

    @Test
    fun failedBatchLeavesZonesOutsideItAlone() {
        add(zone("untouched", 150.0))
        assertEquals("error:invalid_zone", batch(zone("A", 100.0), invalid))
        assertEquals(mapOf("untouched" to 150f), storedRadii())
        assertEquals(setOf("untouched"), registeredIds())
    }

    @Test
    fun failedBatchDoesNotBringBackAnExpiredZone() {
        add(zone("A", 100.0, expiresInMs = 1_500))
        add(rejected)
        Thread.sleep(3_000)
        rejectFromNowOn()
        assertEquals("error:525601", batch(zone("A", 999.0), rejected))
        assertEquals(mapOf("rejected" to 300f), storedRadii())
        assertEquals(setOf("rejected"), registeredIds())
    }

    @Test
    fun failedBatchDoesNotReplaceAZoneThatHasNoSavedCopy() {
        add(zone("A", 100.0))
        // What a version before 1.2.0 left behind: a registered id and no persisted zone.
        prefs.edit().remove("stored_zones").commit()
        rejectFromNowOn()
        assertEquals("error:525601", batch(zone("A", 999.0), rejected))
        assertEquals(emptyMap<String, Float>(), storedRadii())
        assertEquals(setOf("A"), registeredIds())
    }

    /** Issues every call in one main thread pass, like an app that does not await them. */
    private fun callTogether(vararg calls: Pair<String, Any?>): List<String> {
        val latch = CountDownLatch(calls.size)
        val answers = MutableList(calls.size) { "no answer" }
        instrumentation.runOnMainSync {
            calls.forEachIndexed { index, (method, args) ->
                plugin.onMethodCall(MethodCall(method, args), object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        answers[index] = "ok:$result"
                        latch.countDown()
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        answers[index] = "error:$code"
                        latch.countDown()
                    }

                    override fun notImplemented() {
                        answers[index] = "notImplemented"
                        latch.countDown()
                    }
                })
            }
        }
        assertTrue("not every call answered: $answers", latch.await(30, TimeUnit.SECONDS))
        // Give anything still running after the last answer a chance to show up in the state.
        Thread.sleep(1_500)
        return answers
    }

    private fun failingBatchReplacingA() =
        "addGeoFences" to mapOf("zones" to listOf(zone("A", 999.0), rejected))

    @Test
    fun aZoneAddedWhileABatchIsFailingIsNotOverwrittenByTheRollback() {
        add(zone("A", 100.0))
        add(rejected)
        rejectFromNowOn()
        assertEquals(
            listOf("error:525601", "ok:true"),
            callTogether(failingBatchReplacingA(), "addGeofence" to zone("A", 555.0)),
        )
        assertEquals(mapOf("A" to 555f, "rejected" to 300f), storedRadii())
    }

    @Test
    fun aZoneRemovedWhileABatchIsFailingIsNotResurrectedByTheRollback() {
        add(zone("A", 100.0))
        add(rejected)
        rejectFromNowOn()
        assertEquals(
            listOf("error:525601", "ok:true"),
            callTogether(failingBatchReplacingA(), "removeGeofence" to mapOf("zone_id" to "A")),
        )
        assertEquals(mapOf("rejected" to 300f), storedRadii())
        assertEquals(setOf("rejected"), registeredIds())
    }

    @Test
    fun removeAllIssuedWhileABatchIsFailingLeavesNothingBehind() {
        add(zone("A", 100.0))
        add(rejected)
        rejectFromNowOn()
        assertEquals(
            listOf("error:525601", "ok:true"),
            callTogether(failingBatchReplacingA(), "removeAllGeoFences" to null),
        )
        assertEquals(emptyMap<String, Float>(), storedRadii())
        assertEquals(emptySet<String>(), registeredIds())
    }

    @Test
    fun removingAnUnknownZoneSucceeds() {
        assertEquals("ok:true", call("removeGeofence", mapOf("zone_id" to "never_added")))
    }

    @Test
    fun removingARegisteredZoneForgetsIt() {
        add(zone("A", 100.0))
        assertEquals("ok:true", call("removeGeofence", mapOf("zone_id" to "A")))
        assertEquals(emptyMap<String, Float>(), storedRadii())
        assertEquals(emptySet<String>(), registeredIds())
    }
}
