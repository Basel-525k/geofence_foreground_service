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
    /// Starts the Dart callback. `onReady` runs each time Dart reports it can take the trigger.
    func start(onReady: @escaping () -> Void)
    func sendTrigger(
        zoneId: String,
        eventType: String,
        location: LocationMessage?,
        completion: @escaping (Result<Bool, PigeonError>) -> Void
    )
    func shutDown()
}

/// Receives Dart's "ready" call on the background engine.
private final class ReadyReceiver: GeofenceBackgroundHostApi {
    private let onReady: () -> Void

    init(onReady: @escaping () -> Void) {
        self.onReady = onReady
    }

    func backgroundChannelInitialized() throws {
        onReady()
    }
}

final class FlutterBackgroundSession: BackgroundSession {
    private var engine: FlutterEngine?
    private var dart: GeofenceBackgroundFlutterApi?
    private let callbackInformation: FlutterCallbackInformation
    private let registrantCallback: FlutterPluginRegistrantCallback?

    init(
        callbackInformation: FlutterCallbackInformation,
        registrantCallback: FlutterPluginRegistrantCallback?
    ) {
        self.callbackInformation = callbackInformation
        self.registrantCallback = registrantCallback
    }

    func start(onReady: @escaping () -> Void) {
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

        // Lets the handler add and remove zones without the app registering its plugins for
        // background engines. With a registrant callback this sets the same instance again.
        GeofenceHostApiSetup.setUp(
            binaryMessenger: engine.binaryMessenger,
            api: GeofenceForegroundServicePlugin.shared
        )
        GeofenceBackgroundHostApiSetup.setUp(
            binaryMessenger: engine.binaryMessenger,
            api: ReadyReceiver(onReady: onReady)
        )
        dart = GeofenceBackgroundFlutterApi(binaryMessenger: engine.binaryMessenger)
    }

    func sendTrigger(
        zoneId: String,
        eventType: String,
        location: LocationMessage?,
        completion: @escaping (Result<Bool, PigeonError>) -> Void
    ) {
        dart?.onTrigger(
            zoneId: zoneId,
            eventType: eventType,
            location: location,
            completion: completion
        )
    }

    func shutDown() {
        if let engine = engine {
            GeofenceBackgroundHostApiSetup.setUp(binaryMessenger: engine.binaryMessenger, api: nil)
            GeofenceHostApiSetup.setUp(binaryMessenger: engine.binaryMessenger, api: nil)
        }
        dart = nil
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
    private let location: LocationMessage?

    init(
        zoneID: String,
        triggerType: Int,
        location: LocationMessage? = nil,
        flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?
    ) {
        self.zoneID = zoneID
        self.triggerType = triggerType
        self.location = location
        self.flutterPluginRegistrantCallback = flutterPluginRegistrantCallback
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

        session.start { [weak session] in
            session?.sendTrigger(
                zoneId: self.zoneID,
                eventType: "\(self.triggerType)",
                location: self.location
            ) { reply in
                // An error means Dart had no handler, or the handler threw.
                if case .success(true) = reply {
                    taskCompletion.finish(.newData)
                } else {
                    taskCompletion.finish(.failed)
                }
            }
        }
    }
}
