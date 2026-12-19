import 'package:latlng/latlng.dart';

import '../constants/json_keys.dart';
import '../constants/location_update_mode.dart';
import '../models/geofence_event.dart';
import '../models/notification_icon_data.dart';
import '../models/zone.dart';
import 'messages.g.dart';

// Converts the public models to the messages in `messages.g.dart`.
//
// Values are read from the models' `toJson()`, which is what crossed the
// channel before pigeon, so the native sides keep getting the same numbers.

ZoneMessage zoneToMessage(Zone zone) {
  final json = zone.toJson();
  return ZoneMessage(
    id: json[JsonKeys.id] as String,
    radius: json[JsonKeys.radius] as double,
    coordinates: [
      for (final coordinate in json[JsonKeys.coordinates] as List)
        CoordinateMessage(
          latitude: (coordinate as Map)[JsonKeys.latitude] as double,
          longitude: coordinate[JsonKeys.longitude] as double,
        ),
    ],
    notificationResponsivenessMs:
        json[JsonKeys.notificationResponsivenessMs] as int?,
    triggers: (json[JsonKeys.fenceTriggers] as List).cast<int>(),
    expirationDurationMs: json[JsonKeys.fenceExpirationDuration] as int?,
    dwellLoiteringDelayMs: json[JsonKeys.dwellLoiteringDelay] as int?,
    polygonMarginMeters: json[JsonKeys.polygonMarginMeters] as double,
    initialTrigger: json[JsonKeys.initialTrigger] as int,
    repeatInitialTrigger: json[JsonKeys.repeatInitialTrigger] as bool,
  );
}

LocationUpdateModeMessage locationUpdateModeToMessage(LocationUpdateMode mode) {
  switch (mode) {
    case LocationUpdateMode.highAccuracy:
      return LocationUpdateModeMessage.highAccuracy;
    case LocationUpdateMode.balanced:
      return LocationUpdateModeMessage.balanced;
    case LocationUpdateMode.off:
      return LocationUpdateModeMessage.off;
  }
}

NotificationIconMessage notificationIconToMessage(NotificationIconData data) {
  final json = data.toJson();
  return NotificationIconMessage(
    resType: json[JsonKeys.resType] as String,
    resPrefix: json[JsonKeys.resPrefix] as String,
    name: json[JsonKeys.name] as String,
    backgroundColorRgb: json[JsonKeys.backgroundColorRgb] as String?,
  );
}

GeofenceLocation locationFromMessage(LocationMessage message) =>
    GeofenceLocation(
      coordinate: LatLng.degree(message.latitude, message.longitude),
      timestamp: DateTime.fromMillisecondsSinceEpoch(
        message.timestampMs,
        isUtc: true,
      ),
      accuracyMeters: message.accuracyMeters,
    );
