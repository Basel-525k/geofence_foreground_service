// The messages exchanged between Dart and the Android and iOS implementations.
//
// Regenerate after any change, and commit the output:
//
//   dart run pigeon --input pigeons/messages.dart
//   dart format lib/src/messages.g.dart
//
// `tool/check_pigeon.sh` fails when the committed output is out of date, and
// `tool/publish.sh` runs it before publishing.
//
// These types only exist on the wire. The persisted form of a zone is still
// `Zone.toJson()` on the Dart side and the native `Zone` models, so changing a
// message here must not change what is stored.
//
// Asynchronous methods use `@asyncCallback`: `@async` generates Swift
// `async`/`await` and Kotlin `suspend`, and the plugin supports iOS 12.
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartPackageName: 'geofence_foreground_service',
    dartOut: 'lib/src/messages.g.dart',
    kotlinOut:
        'android/src/main/kotlin/com/f2fk/geofence_foreground_service/Messages.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.f2fk.geofence_foreground_service',
    ),
    swiftOut:
        'ios/geofence_foreground_service/Sources/geofence_foreground_service/Messages.g.swift',
    swiftOptions: SwiftOptions(),
  ),
)
class CoordinateMessage {
  CoordinateMessage({required this.latitude, required this.longitude});

  double latitude;
  double longitude;
}

/// A `Zone` as it crosses the channel.
///
/// Field for field what `Zone.toJson()` sends. Triggers stay as raw integers:
/// both native sides do arithmetic on them, including on -1 (`unKnown`), which
/// an enum could not carry unchanged.
class ZoneMessage {
  ZoneMessage({
    required this.id,
    required this.radius,
    required this.coordinates,
    this.notificationResponsivenessMs,
    required this.triggers,
    this.expirationDurationMs,
    this.dwellLoiteringDelayMs,
    required this.polygonMarginMeters,
    required this.initialTrigger,
    this.repeatInitialTrigger = false,
  });

  String id;
  double radius;
  List<CoordinateMessage> coordinates;
  int? notificationResponsivenessMs;

  /// `GeofenceEventType.value` of each trigger.
  List<int> triggers;
  int? expirationDurationMs;
  int? dwellLoiteringDelayMs;
  double polygonMarginMeters;

  /// Bitmask of the initial triggers (1 = enter, 2 = exit, 4 = dwell).
  int initialTrigger;

  /// Report the initial state again if the zone is monitored already. iOS
  /// always does.
  bool repeatInitialTrigger;
}

/// Mirrors `LocationUpdateMode`.
enum LocationUpdateModeMessage { highAccuracy, balanced, off }

/// Mirrors `NotificationIconData.toJson()`. Only used on Android.
class NotificationIconMessage {
  NotificationIconMessage({
    required this.resType,
    required this.resPrefix,
    required this.name,
    this.backgroundColorRgb,
  });

  String resType;
  String resPrefix;
  String name;
  String? backgroundColorRgb;
}

class StartServiceMessage {
  StartServiceMessage({
    required this.notificationChannelId,
    required this.contentTitle,
    required this.contentText,
    this.serviceId,
    required this.callbackHandle,
    required this.isInDebugMode,
    required this.locationUpdateMode,
    this.iconData,
  });

  String notificationChannelId;
  String contentTitle;
  String contentText;
  int? serviceId;
  int callbackHandle;
  bool isInDebugMode;
  LocationUpdateModeMessage locationUpdateMode;
  NotificationIconMessage? iconData;
}

/// Where the device was when a geofence transition was detected.
class LocationMessage {
  LocationMessage({
    required this.latitude,
    required this.longitude,
    required this.timestampMs,
    this.accuracyMeters,
  });

  double latitude;
  double longitude;

  /// Milliseconds since the Unix epoch.
  int timestampMs;
  double? accuracyMeters;
}

/// Calls from the app's engine, or from a background engine, to the plugin.
///
/// Failures that are errors today stay errors, with the same codes.
@HostApi()
abstract class GeofenceHostApi {
  bool startGeofencingService(StartServiceMessage request);

  bool stopGeofencingService();

  bool isForegroundServiceRunning();

  @asyncCallback
  bool addGeofence(ZoneMessage zone);

  @asyncCallback
  bool addGeoFences(List<ZoneMessage> zones);

  @asyncCallback
  bool removeGeofence(String zoneId);

  @asyncCallback
  bool removeAllGeoFences();
}

/// Calls from the headless background engine to the `BackgroundWorker` that
/// started it.
@HostApi()
abstract class GeofenceBackgroundHostApi {
  /// Dart has registered its [GeofenceBackgroundFlutterApi] handler and can
  /// receive the trigger.
  void backgroundChannelInitialized();
}

/// Calls from a `BackgroundWorker` to the Dart code in its headless engine.
@FlutterApi()
abstract class GeofenceBackgroundFlutterApi {
  /// Delivers one geofence transition and answers with the result of the app's
  /// `BackgroundTriggerHandler`.
  ///
  /// [eventType] is the transition as a decimal string, as both workers hold
  /// it today. Android can have none. [location] is null when the platform had
  /// none for the transition.
  @asyncCallback
  bool onTrigger(String zoneId, String? eventType, LocationMessage? location);
}
