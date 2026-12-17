import Foundation
import Flutter

class BackgroundTaskOperation: Operation {
    private let flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?
    private let zoneID: String
    private let triggerType: Int

    /// Set by tests to stand in for running a `BackgroundWorker`.
    var performOverride: ((@escaping (UIBackgroundFetchResult) -> Void) -> Void)?

    init(
        zoneID: String,
        triggerType: Int,
        flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?
    ) {
        self.zoneID = zoneID
        self.triggerType = triggerType
        self.flutterPluginRegistrantCallback = flutterPluginRegistrantCallback
    }

    override func main() {
        let semaphore = DispatchSemaphore(value: 0)

        let worker = BackgroundWorker(
            zoneID: self.zoneID,
            triggerType: self.triggerType,
            flutterPluginRegistrantCallback: self.flutterPluginRegistrantCallback
        )

        let perform = performOverride ?? { worker.performBackgroundRequest($0) }
        DispatchQueue.main.async {
            perform { _ in semaphore.signal() }
        }

        semaphore.wait()
    }
}
