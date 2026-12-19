import Flutter
import UIKit
import CoreLocation

/// The part of `CLLocationManager` that removing a zone needs, so tests can stand in for it.
protocol RegionMonitoring: AnyObject {
    var monitoredRegions: Set<CLRegion> { get }
    func stopMonitoring(for region: CLRegion)
}

extension CLLocationManager: RegionMonitoring {}

public class GeofenceForegroundServicePlugin: NSObject, FlutterPlugin {
    static let identifier = "ps.byshy.geofence"

    private static var flutterPluginRegistrantCallback: FlutterPluginRegistrantCallback?

    @objc
    public static func setPluginRegistrantCallback(_ callback: @escaping FlutterPluginRegistrantCallback) {
        flutterPluginRegistrantCallback = callback
    }

    /// The one instance every Flutter engine in the process talks to: the app's and the headless
    /// ones that run background triggers. Regions belong to the app, not to an engine, so a zone
    /// changed from one engine must be known to the others.
    static let shared: GeofenceForegroundServicePlugin = {
        let instance = GeofenceForegroundServicePlugin()
        instance.locationManager.delegate = instance
        instance.locationManager.desiredAccuracy = kCLLocationAccuracyBest
        instance.locationManager.distanceFilter = 1.0
        return instance
    }()

    private var locationManager = CLLocationManager()

    private lazy var triggerQueue = TriggerQueue()

    /// Set by tests. Removal goes through this; `nil` means `locationManager`.
    var regionMonitorOverride: RegionMonitoring?
    private var regionMonitor: RegionMonitoring { regionMonitorOverride ?? locationManager }

    /// iOS never delivers an event for the state a region is already in when monitoring starts.
    /// Zones added with an initial trigger are parked here until `didDetermineState` answers.
    private var pendingInitialTriggers: [String: Int] = [:] {
        didSet {
            // A zone added by a background handler gets its answer after the handler is done, and
            // the app must still be running by then.
            if pendingInitialTriggers.isEmpty {
                initialStateBackgroundTime?.release()
                initialStateBackgroundTime = nil
            } else if initialStateBackgroundTime == nil {
                initialStateBackgroundTime = BackgroundTime(name: "geofence_initial_state")
            }
        }
    }
    private var initialStateBackgroundTime: BackgroundTime?

    /// `didDetermineState` answers `.unknown` while Core Location has no fix yet. Such a zone stays
    /// pending and is asked again on the next location update and on a short timer (for
    /// `locationUpdateMode: off`, where there are no updates), a bounded number of times.
    private var initialStateAttemptsLeft: [String: Int] = [:]
    private var initialStateTimer: Timer?
    private static let initialStateRetryInterval: TimeInterval = 2
    private static let initialStateMaxAttempts = 10

    /// Right after a zone is added, Core Location can first answer from a stale location and
    /// correct itself moments later (outside, then inside). The initial state is the last answer
    /// given within this time.
    static var initialStateSettleTime: TimeInterval = 1
    private var settlingStates: [String: CLRegionState] = [:]
    private var settleTimers: [String: Timer] = [:]

    /// Zones this instance started monitoring. `monitoredRegions` is updated asynchronously by the
    /// OS, so right after an add it can still miss the new region, and right after a removal it can
    /// still list the old one.
    var startedZoneIds: Set<String> = []

    var monitoredZoneIds: Set<String> {
        Set(regionMonitor.monitoredRegions.map { $0.identifier })
            .subtracting(removedZoneIds)
            .union(startedZoneIds)
    }

    /// Zones this instance removed and has not added again. Core Location can still deliver an
    /// event for a region shortly after `stopMonitoring`, and such an event is dropped.
    var removedZoneIds: Set<String> = []

    /// The region last registered for each zone id. Adding a zone with an id that is already
    /// monitored replaces its region, and until Core Location has caught up `didDetermineState`
    /// can still answer for the old one; such an answer is not the new zone's initial state.
    private var registeredRegions: [String: CLCircularRegion] = [:]

    /// iOS allows at most 20 monitored regions per app.
    private static let maxMonitoredRegions = 20

    public static func register(with registrar: FlutterPluginRegistrar) {
        GeofenceHostApiSetup.setUp(binaryMessenger: registrar.messenger(), api: shared)
    }

    /// Removes the zone from Core Location. Zone ids that are not monitored are a success, as on
    /// Android.
    private func removeZone(_ zoneId: String) {
        clearPendingInitialState(for: zoneId)
        let wasJustStarted = startedZoneIds.remove(zoneId) != nil
        registeredRegions.removeValue(forKey: zoneId)
        removedZoneIds.insert(zoneId)
        stopRegion(zoneId, evenIfNotListed: wasJustStarted)
    }

    /// Removes every zone, including ones added so recently that `monitoredRegions` does not list
    /// them yet.
    private func removeAllZones() {
        clearPendingInitialStates()
        let listed = Set(regionMonitor.monitoredRegions.map { $0.identifier })
        let ids = listed.union(startedZoneIds)
        for zoneId in ids {
            stopRegion(zoneId, evenIfNotListed: true)
        }
        startedZoneIds.removeAll()
        registeredRegions.removeAll()
        removedZoneIds.formUnion(ids)
    }

    private func stopRegion(_ zoneId: String, evenIfNotListed: Bool) {
        if let region = regionMonitor.monitoredRegions.first(where: { $0.identifier == zoneId }) {
            regionMonitor.stopMonitoring(for: region)
        } else if evenIfNotListed {
            // Not in `monitoredRegions` yet. Core Location matches regions by identifier.
            regionMonitor.stopMonitoring(
                for: CLCircularRegion(
                    center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                    radius: 1,
                    identifier: zoneId
                )
            )
        }
    }

    /// Validates every zone before registering any, so a bad zone does not leave the batch
    /// half-applied.
    private func startMonitoring(zones list: [Zone], completion: (Result<Bool, Error>) -> Void) {
        // Zones that replace an already monitored id do not take a new region slot.
        let monitoredIds = monitoredZoneIds
        let newIds = Set(list.map { $0.id }).subtracting(monitoredIds)
        if monitoredIds.count + newIds.count > GeofenceForegroundServicePlugin.maxMonitoredRegions {
            completion(.failure(regionLimitError))
            return
        }

        var regions: [(Zone, CLCircularRegion)] = []
        for zone in list {
            switch makeRegion(for: zone) {
            case .success(let region):
                regions.append((zone, region))
            case .failure(let error):
                completion(.failure(error))
                return
            }
        }

        for (zone, region) in regions {
            startMonitoring(zone: zone, region: region)
        }
        completion(.success(true))
    }

    private func startMonitoring(zone: Zone, completion: (Result<Bool, Error>) -> Void) {
        let monitoredIds = monitoredZoneIds
        if !monitoredIds.contains(zone.id),
           monitoredIds.count >= GeofenceForegroundServicePlugin.maxMonitoredRegions {
            completion(.failure(regionLimitError))
            return
        }

        switch makeRegion(for: zone) {
        case .success(let region):
            startMonitoring(zone: zone, region: region)
            completion(.success(true))
        case .failure(let error):
            completion(.failure(error))
        }
    }

    /// `CLLocationManager.authorizationStatus` (instance) needs iOS 14; the plugin supports 13.
    private var currentAuthorizationStatus: CLAuthorizationStatus {
        if #available(iOS 14.0, *) {
            return locationManager.authorizationStatus
        }
        return CLLocationManager.authorizationStatus()
    }

    private var regionLimitError: FlutterError {
        FlutterError(
            code: "REGION_LIMIT_REACHED",
            message: "iOS can monitor at most \(GeofenceForegroundServicePlugin.maxMonitoredRegions) regions per app",
            details: nil
        )
    }

    private func makeRegion(for zone: Zone) -> Result<CLCircularRegion, FlutterError> {
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            return .failure(
                FlutterError(
                    code: "MONITORING_UNAVAILABLE",
                    message: "Region monitoring is not available on this device",
                    details: nil
                )
            )
        }

        switch currentAuthorizationStatus {
        case .denied, .restricted:
            return .failure(
                FlutterError(
                    code: "permission_denied",
                    message: "Location permission is denied or restricted",
                    details: nil
                )
            )
        default:
            break
        }

        guard let coordinates = zone.coordinates, !coordinates.isEmpty else {
            return .failure(
                FlutterError(
                    code: "INVALID_COORDINATES",
                    message: "Zone coordinates are invalid",
                    details: nil
                )
            )
        }

        guard zone.radius > 0 else {
            return .failure(
                FlutterError(
                    code: "INVALID_RADIUS",
                    message: "Zone radius must be greater than 0",
                    details: nil
                )
            )
        }

        // Same rule as Android: one point is a circle of `radius`; several are monitored as the
        // smallest circle covering all of them plus `polygonMarginMeters` (`radius` is ignored).
        let circle = zoneCircle(
            coordinates: coordinates.map { $0.asCLLocationCoordinate2D },
            radius: zone.radius,
            marginMeters: zone.polygonMarginMeters
        )
        let center = circle.center

        // iOS silently refuses regions larger than this. A polygon that does not fit would be
        // monitored smaller than its outline, so it is reported instead of clamped.
        let maximum = locationManager.maximumRegionMonitoringDistance
        if coordinates.count > 1 && circle.radiusMeters > maximum {
            return .failure(
                FlutterError(
                    code: "ZONE_TOO_LARGE",
                    message: "The zone needs a \(Int(circle.radiusMeters)) m circle; iOS monitors at most \(Int(maximum)) m",
                    details: nil
                )
            )
        }
        let radius = min(circle.radiusMeters, maximum)

        let region = CLCircularRegion(center: center, radius: radius, identifier: zone.id)
        region.notifyOnEntry = zone.triggers?.contains(GeofenceTrigger.enter) ?? true
        region.notifyOnExit = zone.triggers?.contains(GeofenceTrigger.exit) ?? true

        guard region.notifyOnEntry || region.notifyOnExit else {
            return .failure(
                FlutterError(
                    code: "UNSUPPORTED_TRIGGERS",
                    message: "iOS only supports enter and exit triggers; dwell is not available",
                    details: nil
                )
            )
        }

        return .success(region)
    }

    private func startMonitoring(zone: Zone, region: CLCircularRegion) {
        // A pending initial state belongs to the region this replaces, not to this one.
        clearPendingInitialState(for: zone.id)
        removedZoneIds.remove(zone.id)
        registeredRegions[zone.id] = region
        locationManager.startMonitoring(for: region)
        startedZoneIds.insert(zone.id)

        // Mirror Android: report the state the device is already in when the zone is added.
        // `initialTrigger` is a bitmask, so enter | exit reports whichever state the device is in.
        if let initialTrigger = zone.initialTrigger {
            let relevant = initialTrigger & (GeofenceTrigger.enter | GeofenceTrigger.exit)
            if relevant != 0 {
                pendingInitialTriggers[zone.id] = relevant
                initialStateAttemptsLeft[zone.id] = GeofenceForegroundServicePlugin.initialStateMaxAttempts
                locationManager.requestState(for: region)
                scheduleInitialStateRetry()
            }
        }
    }

    private func clearPendingInitialState(for zoneId: String) {
        pendingInitialTriggers.removeValue(forKey: zoneId)
        initialStateAttemptsLeft.removeValue(forKey: zoneId)
        settlingStates.removeValue(forKey: zoneId)
        settleTimers.removeValue(forKey: zoneId)?.invalidate()
        if pendingInitialTriggers.isEmpty {
            initialStateTimer?.invalidate()
            initialStateTimer = nil
        }
    }

    private func clearPendingInitialStates() {
        pendingInitialTriggers.removeAll()
        initialStateAttemptsLeft.removeAll()
        settlingStates.removeAll()
        settleTimers.values.forEach { $0.invalidate() }
        settleTimers.removeAll()
        initialStateTimer?.invalidate()
        initialStateTimer = nil
    }

    /// Asks Core Location again for every zone still waiting for its initial state.
    private func retryPendingInitialStates() {
        guard !pendingInitialTriggers.isEmpty else { return }
        for (zoneId, region) in registeredRegions where pendingInitialTriggers[zoneId] != nil {
            locationManager.requestState(for: region)
        }
    }

    private func scheduleInitialStateRetry() {
        guard initialStateTimer == nil else { return }
        initialStateTimer = Timer.scheduledTimer(
            withTimeInterval: GeofenceForegroundServicePlugin.initialStateRetryInterval,
            repeats: true
        ) { [weak self] _ in
            self?.initialStateRetryTick()
        }
    }

    private func initialStateRetryTick() {
        for zoneId in Array(pendingInitialTriggers.keys) {
            let left = (initialStateAttemptsLeft[zoneId] ?? 0) - 1
            if left <= 0 {
                // Give up: the state stays unknown until the first enter or exit.
                clearPendingInitialState(for: zoneId)
            } else {
                initialStateAttemptsLeft[zoneId] = left
            }
        }
        retryPendingInitialStates()
    }
}

extension GeofenceForegroundServicePlugin: GeofenceHostApi {
    func startGeofencingService(request: StartServiceMessage) throws -> Bool {
        UserDefaultsHelper.storeCallbackHandle(request.callbackHandle)
        UserDefaultsHelper.storeIsDebug(request.isInDebugMode)

        // Asked here, not at plugin registration, so the prompt appears in the context of the
        // app starting the service rather than at launch.
        switch currentAuthorizationStatus {
        case .notDetermined, .authorizedWhenInUse:
            locationManager.requestAlwaysAuthorization()
        default:
            break
        }

        // Region monitoring wakes the app on its own; continuous updates are optional.
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        switch request.locationUpdateMode {
        case .off:
            locationManager.stopUpdatingLocation()
        case .balanced:
            locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            locationManager.distanceFilter = 100
            locationManager.startUpdatingLocation()
        case .highAccuracy:
            locationManager.desiredAccuracy = kCLLocationAccuracyBest
            locationManager.distanceFilter = kCLDistanceFilterNone
            locationManager.startUpdatingLocation()
        }

        return true
    }

    func stopGeofencingService() throws -> Bool {
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.pausesLocationUpdatesAutomatically = true
        locationManager.stopUpdatingLocation()
        clearPendingInitialStates()
        return true
    }

    func isForegroundServiceRunning() throws -> Bool {
        return locationManager.allowsBackgroundLocationUpdates
    }

    func addGeofence(zone: ZoneMessage, completion: @escaping (Result<Bool, Error>) -> Void) {
        guard let zone = Zone(message: zone) else {
            completion(.failure(GFSError.invalidParameters.asFlutterError))
            return
        }
        startMonitoring(zone: zone, completion: completion)
    }

    func addGeoFences(zones: [ZoneMessage], completion: @escaping (Result<Bool, Error>) -> Void) {
        let list = zones.compactMap { Zone(message: $0) }
        guard list.count == zones.count else {
            completion(.failure(GFSError.invalidParameters.asFlutterError))
            return
        }
        startMonitoring(zones: list, completion: completion)
    }

    func removeGeofence(zoneId: String, completion: @escaping (Result<Bool, Error>) -> Void) {
        removeZone(zoneId)
        completion(.success(true))
    }

    func removeAllGeoFences(completion: @escaping (Result<Bool, Error>) -> Void) {
        removeAllZones()
        completion(.success(true))
    }
}

private enum GeofenceTrigger {
    static let enter = 1
    static let exit = 2
}

extension GeofenceForegroundServicePlugin: CLLocationManagerDelegate {
    // Implement CLLocationManagerDelegate methods here
    // For example:

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // A first fix may be what a zone was waiting for to learn whether the device is inside.
        retryPendingInitialStates()
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("Location manager failed: \(error)")
    }

    public func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        // Raised asynchronously (e.g. region limit, no authorization), after addGeofence has
        // already answered, so the best we can do is stop waiting on its initial trigger.
        print("Region monitoring failed for \(region?.identifier ?? "unknown"): \(error)")
        if let identifier = region?.identifier {
            clearPendingInitialState(for: identifier)
            startedZoneIds.remove(identifier)
        }
    }

    public func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        guard pendingInitialTriggers[region.identifier] != nil,
              let circular = region as? CLCircularRegion else {
            return
        }
        if let registered = registeredRegions[region.identifier], !circular.isSameArea(as: registered) {
            // An answer for the region this zone replaced. Ask again for the new one.
            manager.requestState(for: registered)
            return
        }

        // `.unknown` means no answer yet: keep waiting instead of dropping the initial state.
        if state == .unknown {
            return
        }
        initialStateAnswered(state, zoneId: region.identifier)
    }

    /// Records [state] and reports it once no other answer arrived for the settle time.
    func initialStateAnswered(_ state: CLRegionState, zoneId: String) {
        guard pendingInitialTriggers[zoneId] != nil else { return }
        settlingStates[zoneId] = state
        settleTimers[zoneId]?.invalidate()
        settleTimers[zoneId] = Timer.scheduledTimer(
            withTimeInterval: GeofenceForegroundServicePlugin.initialStateSettleTime,
            repeats: false
        ) { [weak self] _ in
            self?.settleInitialState(zoneId: zoneId)
        }
    }

    private func settleInitialState(zoneId: String) {
        guard let initialTrigger = pendingInitialTriggers[zoneId],
              let state = settlingStates[zoneId],
              let region = registeredRegions[zoneId] else {
            clearPendingInitialState(for: zoneId)
            return
        }
        clearPendingInitialState(for: zoneId)

        if state == .inside && initialTrigger & GeofenceTrigger.enter != 0 && region.notifyOnEntry {
            eventHandler(zoneID: zoneId, triggerType: GeofenceTrigger.enter)
        } else if state == .outside && initialTrigger & GeofenceTrigger.exit != 0 && region.notifyOnExit {
            eventHandler(zoneID: zoneId, triggerType: GeofenceTrigger.exit)
        }
    }

    /// A real crossing reports the zone's state itself, so a pending initial state is dropped
    /// instead of reported twice.
    private func crossed(_ zoneId: String) {
        if pendingInitialTriggers[zoneId] != nil {
            clearPendingInitialState(for: zoneId)
        }
    }

    public func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard !removedZoneIds.contains(region.identifier) else { return }
        crossed(region.identifier)
        print("Entered geofence: \(region.identifier)")
        // Perform actions when entering the geofence
        eventHandler(zoneID: region.identifier, triggerType: 1)
    }

    public func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard !removedZoneIds.contains(region.identifier) else { return }
        crossed(region.identifier)
        print("Exited geofence: \(region.identifier)")
        // Perform actions when exiting the geofence
        eventHandler(zoneID: region.identifier, triggerType: 2)
    }

    public func eventHandler(zoneID: String, triggerType: Int) {
        guard
            let callbackHandle = UserDefaultsHelper.getStoredCallbackHandle(),
            let _ = FlutterCallbackCache.lookupCallbackInformation(callbackHandle)
        else {
//            logError("[\(String(describing: self))] \(GFSError.pluginNotInitialized.message)")
            return
        }

        // Create an operation that performs the main part of the background task
        let operation = BackgroundTaskOperation(
            zoneID: zoneID,
            triggerType: triggerType,
            location: locationManager.location.flatMap(LocationMessage.init(location:)),
            flutterPluginRegistrantCallback: GeofenceForegroundServicePlugin.flutterPluginRegistrantCallback
        )

        triggerQueue.add(operation)
    }
}
