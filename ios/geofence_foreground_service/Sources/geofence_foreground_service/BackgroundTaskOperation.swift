import Foundation
import Flutter

class BackgroundTaskOperation: Operation {
    private let flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?
    private let zoneID: String
    private let triggerType: Int
    private let location: LocationMessage?

    /// Set by tests to stand in for running a `BackgroundWorker`.
    var performOverride: ((@escaping (UIBackgroundFetchResult) -> Void) -> Void)?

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

    override func main() {
        let semaphore = DispatchSemaphore(value: 0)

        let worker = BackgroundWorker(
            zoneID: self.zoneID,
            triggerType: self.triggerType,
            location: self.location,
            flutterPluginRegistrantCallback: self.flutterPluginRegistrantCallback
        )

        let perform = performOverride ?? { worker.performBackgroundRequest($0) }
        DispatchQueue.main.async {
            perform { _ in semaphore.signal() }
        }

        semaphore.wait()
    }
}
