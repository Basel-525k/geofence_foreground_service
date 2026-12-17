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
    var answer: Any?
    GeofenceForegroundServicePlugin().handle(
      FlutterMethodCall(methodName: "removeGeofence", arguments: ["zone_id": "never_added"])
    ) { answer = $0 }
    XCTAssertEqual(answer as? Bool, true)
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
    _ = runWorker(session) { $0.call("backgroundChannelInitialized") }
    XCTAssertEqual(session.invokedMethod, "onResultSend")
    XCTAssertEqual(
      session.invokedArguments as? [String: String],
      ["ps.byshy.geofence.ZONE_ID": "home", "ps.byshy.geofence.INPUT_DATA": "2"])
    session.reply?(true)
  }

  func testWorkerSucceedsWhenDartRepliesTrue() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.call("backgroundChannelInitialized")
      $0.reply?(true)
    }
    XCTAssertEqual(results(), [.newData])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerFailsWhenDartRepliesFalse() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.call("backgroundChannelInitialized")
      $0.reply?(false)
    }
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerFailsWhenDartThrows() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.call("backgroundChannelInitialized")
      $0.reply?(FlutterError(code: "error", message: "boom", details: nil))
    }
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerFailsWhenDartRepliesNil() {
    let session = FakeSession()
    let results = runWorker(session) {
      $0.call("backgroundChannelInitialized")
      $0.reply?(nil)
    }
    XCTAssertEqual(results(), [.failed])
  }

  func testWorkerFailsOnAnUnexpectedMethod() {
    let session = FakeSession()
    let results = runWorker(session) { $0.call("somethingElse") }
    XCTAssertEqual(results(), [.failed])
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
    let results = runWorker(session, timeout: 0.05) { $0.call("backgroundChannelInitialized") }
    spin(0.3)
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerIgnoresAReplyThatArrivesAfterTheTimeout() {
    let session = FakeSession()
    let results = runWorker(session, timeout: 0.05) { $0.call("backgroundChannelInitialized") }
    spin(0.3)
    session.reply?(true)
    XCTAssertEqual(results(), [.failed])
    XCTAssertEqual(session.shutDownCount, 1)
  }

  func testWorkerDoesNotTimeOutAfterDartReplied() {
    let session = FakeSession()
    let results = runWorker(session, timeout: 0.05) {
      $0.call("backgroundChannelInitialized")
      $0.reply?(true)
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
  ) -> (answer: Any?, stopped: [String], plugin: GeofenceForegroundServicePlugin) {
    let monitor = FakeRegionMonitor(monitored)
    let plugin = GeofenceForegroundServicePlugin()
    plugin.regionMonitorOverride = monitor
    plugin.startedZoneIds = justStarted
    var answer: Any?
    plugin.handle(
      FlutterMethodCall(methodName: "removeGeofence", arguments: ["zone_id": zoneId])
    ) { answer = $0 }
    return (answer, monitor.stopped, plugin)
  }

  func testRemovingAMonitoredZoneStopsOnlyThatZone() {
    let outcome = remove("home", monitored: ["home", "work"])
    XCTAssertEqual(outcome.answer as? Bool, true)
    XCTAssertEqual(outcome.stopped, ["home"])
  }

  func testRemovingAZoneNotYetInMonitoredRegionsStillStopsIt() {
    let outcome = remove("home", monitored: [], justStarted: ["home"])
    XCTAssertEqual(outcome.answer as? Bool, true)
    XCTAssertEqual(outcome.stopped, ["home"])
    XCTAssertFalse(outcome.plugin.startedZoneIds.contains("home"))
  }

  func testRemovingAZoneInBothListsStopsItOnce() {
    let outcome = remove("home", monitored: ["home"], justStarted: ["home"])
    XCTAssertEqual(outcome.stopped, ["home"])
  }

  func testRemovingAnUnknownZoneTouchesNothing() {
    let outcome = remove("nope", monitored: ["work"], justStarted: ["gym"])
    XCTAssertEqual(outcome.answer as? Bool, true)
    XCTAssertEqual(outcome.stopped, [])
    XCTAssertEqual(outcome.plugin.startedZoneIds, ["gym"])
  }

  func testRemovingWithoutAZoneIdIsAnError() {
    var answer: Any?
    GeofenceForegroundServicePlugin().handle(
      FlutterMethodCall(methodName: "removeGeofence", arguments: [String: Any]())
    ) { answer = $0 }
    XCTAssertTrue(answer is FlutterError)
  }

  func testCodableCoordinateBridge() {
    let coord = CodableCoordinate(latitude: 9.0, longitude: 8.0)
    let cl = coord.asCLLocationCoordinate2D
    XCTAssertEqual(cl.latitude, 9.0, accuracy: 1e-9)
    XCTAssertEqual(cl.longitude, 8.0, accuracy: 1e-9)
  }
}

private final class FakeSession: BackgroundSession {
  private var onCall: ((FlutterMethodCall, @escaping FlutterResult) -> Void)?
  private(set) var invokedMethod: String?
  private(set) var invokedArguments: Any?
  private(set) var reply: FlutterResult?
  private(set) var shutDownCount = 0

  func start(onCall: @escaping (FlutterMethodCall, @escaping FlutterResult) -> Void) {
    self.onCall = onCall
  }

  func invoke(_ method: String, arguments: Any?, result: @escaping FlutterResult) {
    invokedMethod = method
    invokedArguments = arguments
    reply = result
  }

  func shutDown() { shutDownCount += 1 }

  func call(_ method: String) {
    onCall?(FlutterMethodCall(methodName: method, arguments: nil)) { _ in }
  }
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
