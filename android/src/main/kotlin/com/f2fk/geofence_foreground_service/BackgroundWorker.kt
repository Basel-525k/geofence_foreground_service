package com.f2fk.geofence_foreground_service

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.concurrent.futures.CallbackToFutureAdapter
import androidx.work.ListenableWorker
import androidx.work.WorkerParameters
import com.f2fk.geofence_foreground_service.utils.DebugHelper
import com.f2fk.geofence_foreground_service.utils.SharedPreferenceHelper
import com.f2fk.geofence_foreground_service.utils.getTriggerLocation
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.loader.FlutterLoader
import io.flutter.view.FlutterCallbackInformation
import java.util.Random

/***
 * A simple worker that will post your input back to your Flutter application.
 *
 * It will block the background thread until a value of either true or false is received back from Flutter code.
 */
class BackgroundWorker(
    applicationContext: Context,
    private val workerParams: WorkerParameters
) : ListenableWorker(applicationContext, workerParams) {

    companion object {
        const val TAG = "GeofenceService"

        const val PAYLOAD_KEY = "ps.byshy.geofence.INPUT_DATA"
        const val ZONE_ID = "ps.byshy.geofence.ZONE_ID"
        const val IS_IN_DEBUG_MODE_KEY = "ps.byshy.geofence.IS_IN_DEBUG_MODE_KEY"

        // Upper bound for the Dart handler to answer. Without it a handler that never
        // completes (or a callback that never calls `handleTrigger`) would keep the worker,
        // and its engine, alive until WorkManager's own 10 minute limit.
        private const val DART_RESPONSE_TIMEOUT_MS = 3 * 60 * 1000L

        private val flutterLoader = FlutterLoader()
    }

    private val payload
        get() = workerParams.inputData.getString(PAYLOAD_KEY)

    private val zoneId
        get() = workerParams.inputData.getString(ZONE_ID)!!

    private val isInDebug
        get() = workerParams.inputData.getBoolean(IS_IN_DEBUG_MODE_KEY, false)

    private val randomThreadIdentifier = Random().nextInt()
    private var engine: FlutterEngine? = null

    private var startTime: Long = 0

    private var isFinished = false
    private val timeoutHandler = Handler(Looper.getMainLooper())
    private val timeoutRunnable = Runnable {
        Log.e(TAG, "Dart handler did not respond within $DART_RESPONSE_TIMEOUT_MS ms")
        stopEngine(Result.failure())
    }

    private var completer: CallbackToFutureAdapter.Completer<Result>? = null

    private var resolvableFuture = CallbackToFutureAdapter.getFuture { completer ->
        this.completer = completer
        null
    }

    override fun startWork(): ListenableFuture<Result> {
        startTime = System.currentTimeMillis()

        engine = FlutterEngine(applicationContext)

        if (!flutterLoader.initialized()) {
            flutterLoader.startInitialization(applicationContext)
        }

        flutterLoader.ensureInitializationCompleteAsync(
            applicationContext,
            null,
            Handler(Looper.getMainLooper())
        ) {
            val callbackHandle = SharedPreferenceHelper.getCallbackHandle(applicationContext)
            val callbackInfo = FlutterCallbackInformation.lookupCallbackInformation(callbackHandle)
            val dartBundlePath = flutterLoader.findAppBundlePath()

            // A missing or stale handle (e.g. after an app update) yields no callback info;
            // executing it would throw and leave the returned future unresolved forever.
            if (callbackInfo == null) {
                Log.e(TAG, "No Dart callback found for handle $callbackHandle; call startGeofencingService again")
                stopEngine(Result.failure())
                return@ensureInitializationCompleteAsync
            }

            if (isInDebug) {
                DebugHelper.postTaskStarting(
                    applicationContext,
                    randomThreadIdentifier,
                    zoneId,
                    payload,
                    callbackHandle,
                    callbackInfo,
                    dartBundlePath
                )
            }

            timeoutHandler.postDelayed(timeoutRunnable, DART_RESPONSE_TIMEOUT_MS)

            engine?.let { engine ->
                val messenger = engine.dartExecutor.binaryMessenger
                val dart = GeofenceBackgroundFlutterApi(messenger)
                GeofenceBackgroundHostApi.setUp(messenger, object : GeofenceBackgroundHostApi {
                    override fun backgroundChannelInitialized() = sendTrigger(dart)
                })

                engine.dartExecutor.executeDartCallback(
                    DartExecutor.DartCallback(
                        applicationContext.assets,
                        dartBundlePath,
                        callbackInfo
                    )
                )
            }
        }

        return resolvableFuture
    }

    override fun onStopped() {
        stopEngine(null)
    }

    private fun stopEngine(result: Result?) {
        // The timeout, a Dart reply and onStopped can race; only the first one wins.
        if (isFinished) return
        isFinished = true
        timeoutHandler.removeCallbacks(timeoutRunnable)

        val fetchDuration = System.currentTimeMillis() - startTime

        if (isInDebug) {
            DebugHelper.postTaskCompleteNotification(
                applicationContext,
                randomThreadIdentifier,
                zoneId,
                payload,
                fetchDuration,
                result ?: Result.failure()
            )
        }

        // No result indicates we were signalled to stop by WorkManager.  The result is already
        // STOPPED, so no need to resolve another one.
        if (result != null) {
            this.completer?.set(result)
        }

        // If stopEngine is called from `onStopped`, it may not be from the main thread.
        Handler(Looper.getMainLooper()).post {
            engine?.destroy()
            engine = null
        }
    }

    /** Dart is ready: hand it the trigger and finish with its answer. */
    private fun sendTrigger(dart: GeofenceBackgroundFlutterApi) {
        dart.onTrigger(zoneId, payload, workerParams.inputData.getTriggerLocation()) { reply ->
            reply.fold(
                onSuccess = { wasSuccessful ->
                    stopEngine(if (wasSuccessful) Result.success() else Result.retry())
                },
                onFailure = { e ->
                    // No handler on the Dart side, or the handler threw.
                    val code = (e as? FlutterError)?.code
                    Log.e(TAG, "errorCode: $code, errorMessage: ${e.message}")
                    stopEngine(Result.failure())
                }
            )
        }
    }
}
