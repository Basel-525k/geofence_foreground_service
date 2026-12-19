import 'package:latlng/latlng.dart';

import '../constants/geofence_event_type.dart';

/// A transition of one geofence zone.
class GeofenceEvent {
  const GeofenceEvent({
    required this.zoneId,
    required this.type,
    this.location,
  });

  /// The id the zone was added with.
  final String zoneId;

  final GeofenceEventType type;

  /// Where the device was when the transition was detected.
  ///
  /// Null when the platform had no location for it. It can also be older than
  /// the transition, so check [GeofenceLocation.timestamp] and
  /// [GeofenceLocation.accuracyMeters] before relying on it.
  final GeofenceLocation? location;

  @override
  String toString() => 'GeofenceEvent($zoneId, ${type.name}, $location)';
}

/// A location fix reported by the platform.
class GeofenceLocation {
  const GeofenceLocation({
    required this.coordinate,
    required this.timestamp,
    this.accuracyMeters,
  });

  final LatLng coordinate;

  /// When the fix was taken, in UTC.
  final DateTime timestamp;

  /// The horizontal accuracy radius in meters, or null when it is unknown.
  final double? accuracyMeters;

  // No coordinates, so that logging an event does not log where the user is.
  @override
  String toString() =>
      'GeofenceLocation(accuracyMeters: $accuracyMeters, timestamp: $timestamp)';
}
