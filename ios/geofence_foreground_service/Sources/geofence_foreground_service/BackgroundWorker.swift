import Foundation
import Flutter

/// Runs a completion at most once: with the value passed to `finish`, or with `timeoutValue` if
/// nobody called `finish` in time. Main thread only.
final class TimedCompletion<Value> {
    private var completion: ((Value) -> Void)?
    private var timeoutWork: DispatchWorkItem?

    init(timeout: TimeInterval, timeoutValue: Value, completion: @escaping (Value) -> Void) {
        self.completion = completion
        // Strong capture on purpose: the pending timeout must keep this alive until it fires.
        let work = DispatchWorkItem { self.finish(timeoutValue) }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    func finish(_ value: Value) {
        guard let completion = completion else { return }
        self.completion = nil
        timeoutWork?.cancel()
        timeoutWork = nil
        completion(value)
    }
}

/// The parts of a headless Flutter engine that running a trigger needs.
protocol BackgroundSession: AnyObject {
    func start(onCall: @escaping (FlutterMethodCall, @escaping FlutterResult) -> Void)
    func invoke(_ method: String, arguments: Any?, result: @escaping FlutterResult)
    func shutDown()
}

final class FlutterBackgroundSession: BackgroundSession {
    private var engine: FlutterEngine?
    private var channel: FlutterMethodChannel?
    private let callbackInformation: FlutterCallbackInformation
    private let registrantCallback: FlutterPluginRegistrantCallback?

    init(
        callbackInformation: FlutterCallbackInformation,
        registrantCallback: FlutterPluginRegistrantCallback?
    ) {
        self.callbackInformation = callbackInformation
        self.registrantCallback = registrantCallback
    }

    func start(onCall: @escaping (FlutterMethodCall, @escaping FlutterResult) -> Void) {
        let engine = FlutterEngine(
            name: "\(GeofenceForegroundServicePlugin.identifier).BackgroundFetch",
            project: nil,
            allowHeadlessExecution: true
        )
        self.engine = engine

        engine.run(
            withEntrypoint: callbackInformation.callbackName,
            libraryURI: callbackInformation.callbackLibraryPath
        )
        registrantCallback?(engine)

        let channel = FlutterMethodChannel(
            name: BackgroundWorker.BackgroundChannel.name,
            binaryMessenger: engine.binaryMessenger
        )
        channel.setMethodCallHandler { call, result in onCall(call, result) }
        self.channel = channel
    }

    func invoke(_ method: String, arguments: Any?, result: @escaping FlutterResult) {
        channel?.invokeMethod(method, arguments: arguments, result: result)
    }

    func shutDown() {
        channel?.setMethodCallHandler(nil)
        channel = nil
        engine?.destroyContext()
        engine = nil
    }
}

class BackgroundWorker {
    /// Upper bound for the Dart handler to answer, same as on Android. Without it a handler that
    /// never completes (or a callback that never calls `handleTrigger`) would block the operation
    /// forever and leak its engine.
    private static let dartResponseTimeout: TimeInterval = 3 * 60

    let flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?
    private let zoneID: String
    private let triggerType: Int

    init(
        zoneID: String,
        triggerType: Int,
        flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?
    ) {
        self.zoneID = zoneID
        self.triggerType = triggerType
        self.flutterPluginRegistrantCallback = flutterPluginRegistrantCallback
    }

    fileprivate struct BackgroundChannel {
        static let name = "\(GeofenceForegroundServicePlugin.identifier)/background_geofence_foreground_service"
        static let initialized = "backgroundChannelInitialized"
        static let onResultSendCommand = "onResultSend"
    }

    /// The result is discardable due to how [BackgroundTaskOperation] works.
    @discardableResult
    func performBackgroundRequest(_ completionHandler: @escaping (UIBackgroundFetchResult) -> Void) -> Bool {
        guard let callbackHandle = UserDefaultsHelper.getStoredCallbackHandle(),
            let flutterCallbackInformation = FlutterCallbackCache.lookupCallbackInformation(callbackHandle)
            else {
//                logError("[\(String(describing: self))] \(GFSError.pluginNotInitialized.message)")
                completionHandler(.failed)
                return false
        }

        let taskSessionStart = Date()
        let taskSessionIdentifier = UUID()

        let debugHelper = DebugNotificationHelper(taskSessionIdentifier)

        debugHelper.showStartFetchNotification(
            startDate: taskSessionStart,
            callBackHandle: callbackHandle,
            callbackInfo: flutterCallbackInformation
        )

        let session = FlutterBackgroundSession(
            callbackInformation: flutterCallbackInformation,
            registrantCallback: flutterPluginRegistrantCallback
        )

        run(session: session, timeout: BackgroundWorker.dartResponseTimeout) { result in
            let taskSessionCompleter = Date()
            debugHelper.showCompletedFetchNotification(
                completedDate: taskSessionCompleter,
                result: result,
                elapsedTime: taskSessionCompleter.timeIntervalSince(taskSessionStart)
            )
            completionHandler(result)
        }

        return true
    }

    /// Runs one trigger in `session`. Shuts the session down and calls `completion` exactly once:
    /// when Dart answers, or after `timeout`, whichever comes first. Main thread only.
    func run(
        session: BackgroundSession,
        timeout: TimeInterval,
        completion: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let taskCompletion = TimedCompletion<UIBackgroundFetchResult>(
            timeout: timeout,
            timeoutValue: .failed
        ) { result in
            session.shutDown()
            completion(result)
        }

        session.start { [weak session] call, result in
            switch call.method {
            case BackgroundChannel.initialized:
                result(true)    // Agree to Flutter's method invocation

                let arguments = [
                    "ps.byshy.geofence.ZONE_ID": self.zoneID,
                    "ps.byshy.geofence.INPUT_DATA": "\(self.triggerType)"
                ]

                session?.invoke(BackgroundChannel.onResultSendCommand, arguments: arguments) { reply in
                    taskCompletion.finish((reply as? Bool ?? false) ? .newData : .failed)
                }
            default:
                result(GFSError.unhandledMethod(call.method).asFlutterError)
                taskCompletion.finish(.failed)
            }
        }
    }
}
