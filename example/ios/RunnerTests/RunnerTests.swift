import CoreLocation
import Flutter
import XCTest

@testable import geofence_foreground_service

/// Exercises plugin Swift models and helpers linked via CocoaPods (Flutter available).
/// Android-style JVM unit tests for similar logic live under `android/src/test/`.
final class RunnerTests: XCTestCase {

  func testZoneDecodesFromPluginModelJson() throws {
    let json = """
    {
      "id": "host_check",
      "radius": 50,
      "coordinates": [{"latitude": 1.0, "longitude": 2.0}],
      "notification_responsiveness_ms": 5000
    }
    """.data(using: .utf8)!

    let zone = try JSONDecoder().decode(Zone.self, from: json)
    XCTAssertEqual(zone.id, "host_check")
    XCTAssertEqual(zone.radius, 50.0, accuracy: 1e-9)
    XCTAssertEqual(zone.coordinates?.count, 1)
    XCTAssertEqual(zone.notificationResponsivenessMs, 5000)
  }

  func testCalculateCenterAveragesCoordinates() {
    let c = calculateCenter(
      coordinates: [
        CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0),
        CLLocationCoordinate2D(latitude: 2.0, longitude: 4.0),
      ])
    XCTAssertEqual(c.latitude, 1.0, accuracy: 1e-9)
    XCTAssertEqual(c.longitude, 2.0, accuracy: 1e-9)
  }

  func testCalculateCenterSinglePoint() {
    let p = CLLocationCoordinate2D(latitude: 3.0, longitude: 5.0)
    let c = calculateCenter(coordinates: [p])
    XCTAssertEqual(c.latitude, p.latitude, accuracy: 1e-9)
    XCTAssertEqual(c.longitude, p.longitude, accuracy: 1e-9)
  }

  func testTimedCompletionFiresWithTimeoutValueWhenNobodyAnswers() {
    let done = expectation(description: "completed")
    _ = TimedCompletion(timeout: 0.05, timeoutValue: "timeout") { value in
      XCTAssertEqual(value, "timeout")
      done.fulfill()
    }
    wait(for: [done], timeout: 2)
  }

  func testTimedCompletionKeepsTheFirstAnswerOnly() {
    var values: [String] = []
    let completion = TimedCompletion(timeout: 0.05, timeoutValue: "timeout") { values.append($0) }
    completion.finish("reply")
    completion.finish("late reply")

    let pastTimeout = expectation(description: "past the timeout")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { pastTimeout.fulfill() }
    wait(for: [pastTimeout], timeout: 2)
    XCTAssertEqual(values, ["reply"])
  }

  func testRemovingAnUnknownZoneSucceeds() {
    var answer: Result<Bool, Error>?
    GeofenceForegroundServicePlugin().removeGeofence(zoneId: "never_added") { answer = $0 }
    XCTAssertEqual(try answer?.get(), true)
  }

  // MARK: - Messages

  private func message(
    id: String = "full",
    radius: Double = 75.5,
    coordinates: [CoordinateMessage] = [
      CoordinateMessage(latitude: 1.5, longitude: 2.5),
      CoordinateMessage(latitude: -3.25, longitude: 4),
    ],
    polygonMarginMeters: Double = 12.5
  ) -> ZoneMessage {
    ZoneMessage(
      id: id,
      radius: radius,
      coordinates: coordinates,
      notificationResponsivenessMs: 3000,
      triggers: [2, 4, -1],
      expirationDurationMs: 60_000,
      dwellLoiteringDelayMs: 30_000,
      polygonMarginMeters: polygonMarginMeters,
      initialTrigger: 3
    )
  }

  func testAZoneMessageGivesTheZoneTheMethodChannelJsonGave() throws {
    let json = """
      {
        "id": "full",
        "radius": 75.5,
        "coordinates": [{"latitude": 1.5, "longitude": 2.5}, {"latitude": -3.25, "longitude": 4}],
        "notification_responsiveness_ms": 3000,
        "fence_triggers": [2, 4, -1],
        "fence_expiration_duration": 60000,
        "fence_dwell_loitering_delay": 30000,
        "polygon_margin_m": 12.5,
        "fence_initial_trigger": 3
      }
      """.data(using: .utf8)!
    let fromJson = try JSONDecoder().decode(Zone.self, from: json)

    let zone = try XCTUnwrap(Zone(message: message()))

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    XCTAssertEqual(
      String(data: try encoder.encode(zone), encoding: .utf8),
      String(data: try encoder.encode(fromJson), encoding: .utf8))
    XCTAssertEqual(zone.triggers, [2, 4, -1])
    XCTAssertEqual(zone.initialTrigger, 3)
  }

  func testAZoneMessageWithANonFiniteNumberIsRejected() {
    XCTAssertNil(Zone(message: message(radius: .nan)))
    XCTAssertNil(Zone(message: message(polygonMarginMeters: .infinity)))
    XCTAssertNil(
      Zone(message: message(coordinates: [CoordinateMessage(latitude: .nan, longitude: 0)])))
    XCTAssertNil(
      Zone(message: message(coordinates: [CoordinateMessage(latitude: 0, longitude: -.infinity)])))
  }

  func testAddingANonFiniteZoneIsInvalidParameters() {
    var single: Result<Bool, Error>?
    var batch: Result<Bool, Error>?
    let plugin = GeofenceForegroundServicePlugin()
    plugin.addGeofence(zone: message(radius: .nan)) { single = $0 }
    plugin.addGeoFences(zones: [message(), message(radius: .infinity)]) { batch = $0 }

    for answer in [single, batch] {
      guard case .failure(let error as FlutterError)? = answer else {
        return XCTFail("expected a FlutterError, got \(String(describing: answer))")
      }
      XCTAssertEqual(error.code, GFSError.invalidParameters.code)
    }
    XCTAssertEqual(plugin.startedZoneIds, [])
  }

  // MARK: - Background trigger

  private func runWorker(
    _ session: FakeSession,
    timeout: TimeInterval = 5,
    drive: (FakeSession) -> Void = { _ in }
  ) -> () -> [UIBackgroundFetchResult] {
    var results: [UIBackgroundFetchResult] = []
    BackgroundWorker(zoneID: "home", triggerType: 2, flutterPluginRegistrantCallback: nil)
      .run(session: session, timeout: timeout) { results.append($0) }
    drive(session)
    return { results }
  }

  private func spin(_ seconds: TimeInterval) {
    let elapsed = expectation(description: "elapsed")
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { elapsed.fulfill() }
    wait(for: [elapsed], timeout: seconds + 2)
  }

  func testWorkerPassesZoneAndTriggerToDart() {
    let session = FakeSession()
    _ = runWorker(session) { $0.ready() }
    XCTAssertEqual(session.sentZoneId, "home")
    XCTAssertEqual(session.sentEventType, "2")
    session.reply?(.success(true))
  }

  func testWorkerSucceedsWhenDartRepliesTrue() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.ready()
      $0.reply?(.success(true))
    }
    XCTAssertEqual(results(), [.newData])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerFailsWhenDartRepliesFalse() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.ready()
      $0.reply?(.success(false))
    }
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerFailsWhenDartThrows() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.ready()
      $0.reply?(.failure(PigeonError(code: "error", message: "boom", details: nil)))
    }
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerFailsWhenDartHasNoTriggerHandler() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.ready()
      $0.reply?(.failure(PigeonError(code: "channel-error", message: nil, details: "")))
    }
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerSendsTheTriggerAgainIfDartIsReadyTwiceButFinishesOnce() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.ready()
      $0.reply?(.success(true))
      $0.ready()
      $0.reply?(.success(false))
    }
    XCTAssertEqual(session.sendCount, 2)
    XCTAssertEqual(results(), [.newData])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerTimesOutWhenHandleTriggerIsNeverCalled() {
    let session = FakeSession()
    let results = runWorker(session, timeout: 0.05)
    XCTAssertEqual(results(), [])
    XCTAssertEqual(session.shutDownCount, 0)
    spin(0.3)
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerTimesOutWhenTheHandlerNeverReplies() {
    let session = FakeSession()
    let results = runWorker(session, timeout: 0.05) { $0.ready() }
    spin(0.3)
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerIgnoresAReplyThatArrivesAfterTheTimeout() {
    let session = FakeSession()
    let results = runWorker(session, timeout: 0.05) { $0.ready() }
    spin(0.3)
    session.reply?(.success(true))
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerDoesNotTimeOutAfterDartReplied() {
    let session = FakeSession()
    let results = runWorker(session, timeout: 0.05) {
      $0.ready()
      $0.reply?(.success(true))
    }
    spin(0.3)
    XCTAssertEqual(results(), [.newData])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testOperationStaysBusyUntilTheWorkerCompletes() {
    let operation = BackgroundTaskOperation(
      zoneID: "home", triggerType: 1, flutterPluginRegistrantCallback: nil)
    var complete: ((UIBackgroundFetchResult) -> Void)?
    let started = expectation(description: "worker started")
    operation.performOverride = {
      complete = $0
      started.fulfill()
    }
    let finished = expectation(description: "operation finished")
    operation.completionBlock = { finished.fulfill() }
    OperationQueue().addOperation(operation)

    wait(for: [started], timeout: 2)
    XCTAssertFalse(operation.isFinished)
    complete?(.failed)
    wait(for: [finished], timeout: 2)
    XCTAssertTrue(operation.isFinished)
  }

  // MARK: - Removing a zone

  private func remove(
    _ zoneId: String, monitored: [String], justStarted: Set<String> = []
  ) -> (answer: Bool?, stopped: [String], plugin: GeofenceForegroundServicePlugin) {
    let monitor = FakeRegionMonitor(monitored)
    let plugin = GeofenceForegroundServicePlugin()
    plugin.regionMonitorOverride = monitor
    plugin.startedZoneIds = justStarted
    var answer: Result<Bool, Error>?
    plugin.removeGeofence(zoneId: zoneId) { answer = $0 }
    return (try? answer?.get(), monitor.stopped, plugin)
  }

  func testRemovingAMonitoredZoneStopsOnlyThatZone() {
    let outcome = remove("home", monitored: ["home", "work"])
    XCTAssertEqual(outcome.answer, true)
    XCTAssertEqual(outcome.stopped, ["home"])
  }

  func testRemovingAZoneNotYetInMonitoredRegionsStillStopsIt() {
    let outcome = remove("home", monitored: [], justStarted: ["home"])
    XCTAssertEqual(outcome.answer, true)
    XCTAssertEqual(outcome.stopped, ["home"])
    XCTAssertFalse(outcome.plugin.startedZoneIds.contains("home"))
  }

  func testRemovingAZoneInBothListsStopsItOnce() {
    let outcome = remove("home", monitored: ["home"], justStarted: ["home"])
    XCTAssertEqual(outcome.stopped, ["home"])
  }

  func testRemovingAnUnknownZoneTouchesNothing() {
    let outcome = remove("nope", monitored: ["work"], justStarted: ["gym"])
    XCTAssertEqual(outcome.answer, true)
    XCTAssertEqual(outcome.stopped, [])
    XCTAssertEqual(outcome.plugin.startedZoneIds, ["gym"])
  }

  func testRemovingAllStopsZonesNotYetInMonitoredRegions() {
    let monitor = FakeRegionMonitor(["home"])
    let plugin = GeofenceForegroundServicePlugin()
    plugin.regionMonitorOverride = monitor
    plugin.startedZoneIds = ["home", "gym"]
    var answer: Result<Bool, Error>?
    plugin.removeAllGeoFences { answer = $0 }

    XCTAssertEqual(try? answer?.get(), true)
    XCTAssertEqual(Set(monitor.stopped), ["home", "gym"])
    XCTAssertEqual(monitor.stopped.count, 2)
    XCTAssertEqual(plugin.startedZoneIds, [])
    XCTAssertEqual(plugin.removedZoneIds, ["home", "gym"])
  }

  func testARemovedZoneIsRememberedUntilItIsAddedAgain() {
    let outcome = remove("home", monitored: ["home"])
    XCTAssertEqual(outcome.plugin.removedZoneIds, ["home"])

    var answer: Result<Bool, Error>?
    outcome.plugin.addGeofence(zone: message(id: "home")) { answer = $0 }
    XCTAssertEqual(try? answer?.get(), true)
    XCTAssertEqual(outcome.plugin.removedZoneIds, [])
  }

  func testRegionsCompareByArea() {
    let center = CLLocationCoordinate2D(latitude: 1, longitude: 2)
    let a = CLCircularRegion(center: center, radius: 100, identifier: "z")
    let same = CLCircularRegion(center: center, radius: 100, identifier: "z")
    let moved = CLCircularRegion(
      center: CLLocationCoordinate2D(latitude: 1.001, longitude: 2), radius: 100, identifier: "z")
    let bigger = CLCircularRegion(center: center, radius: 200, identifier: "z")
    XCTAssertTrue(a.isSameArea(as: same))
    XCTAssertFalse(a.isSameArea(as: moved))
    XCTAssertFalse(a.isSameArea(as: bigger))
  }

  func testCodableCoordinateBridge() {
    let coord = CodableCoordinate(latitude: 9.0, longitude: 8.0)
    let cl = coord.asCLLocationCoordinate2D
    XCTAssertEqual(cl.latitude, 9.0, accuracy: 1e-9)
    XCTAssertEqual(cl.longitude, 8.0, accuracy: 1e-9)
  }
}

private final class FakeSession: BackgroundSession {
  private var onReady: (() -> Void)?
  private(set) var sentZoneId: String?
  private(set) var sentEventType: String?
  private(set) var sendCount = 0
  private(set) var reply: ((Result<Bool, PigeonError>) -> Void)?
  private(set) var shutDownCount = 0

  func start(onReady: @escaping () -> Void) {
    self.onReady = onReady
  }

  func sendTrigger(
    zoneId: String, eventType: String, completion: @escaping (Result<Bool, PigeonError>) -> Void
  ) {
    sentZoneId = zoneId
    sentEventType = eventType
    sendCount += 1
    reply = completion
  }

  func shutDown() { shutDownCount += 1 }

  /// Dart reporting that its trigger handler is registered.
  func ready() { onReady?() }
}

private final class FakeRegionMonitor: RegionMonitoring {
  private(set) var monitoredRegions: Set<CLRegion>
  private(set) var stopped: [String] = []

  init(_ ids: [String]) {
    monitoredRegions = Set(
      ids.map {
        CLCircularRegion(
          center: CLLocationCoordinate2D(latitude: 1, longitude: 1), radius: 100, identifier: $0)
      })
  }

  func stopMonitoring(for region: CLRegion) { stopped.append(region.identifier) }
}
