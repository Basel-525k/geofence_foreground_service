import UIKit

/// How to ask the system for time to finish work in the background.
struct BackgroundTimeProvider {
    let begin: (_ name: String, _ onExpired: @escaping () -> Void) -> UIBackgroundTaskIdentifier
    let end: (UIBackgroundTaskIdentifier) -> Void

    static let application = BackgroundTimeProvider(
        begin: { name, onExpired in
            UIApplication.shared.beginBackgroundTask(withName: name) { onExpired() }
        },
        end: { UIApplication.shared.endBackgroundTask($0) }
    )
}

/// Keeps the app from being suspended from its creation until `release()`, or until the system
/// takes the time back. Main thread only.
final class BackgroundTime {
    private let provider: BackgroundTimeProvider
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String, provider: BackgroundTimeProvider = .application) {
        self.provider = provider
        // Strong capture on purpose: the system must always get its answer. A task that is not
        // ended when its time is up gets the app killed.
        identifier = provider.begin(name) { self.release() }
    }

    func release() {
        guard identifier != .invalid else { return }
        let ending = identifier
        identifier = .invalid
        provider.end(ending)
    }
}

/// Runs background triggers one at a time, in the order they arrived, as WorkManager does on
/// Android. Each holds background time from its arrival until it is done. Main thread only.
final class TriggerQueue {
    private let queue: OperationQueue
    private let provider: BackgroundTimeProvider

    init(provider: BackgroundTimeProvider = .application) {
        self.provider = provider
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    func add(_ operation: Operation) {
        let time = BackgroundTime(name: "geofence_trigger", provider: provider)
        operation.completionBlock = {
            DispatchQueue.main.async { time.release() }
        }
        queue.addOperation(operation)
    }
}
