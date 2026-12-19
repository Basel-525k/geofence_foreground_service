import '../constants/geofence_event_type.dart';
import 'geofence_event.dart';

/// Function that executes your background trigger.
/// You should return whether the task ran successfully or not.
///
/// [zoneId] Returns the value you provided when registering the geofence.
typedef BackgroundTriggerHandler =
    Future<bool> Function(String zoneId, GeofenceEventType triggerType);

/// Handles one [GeofenceEvent] in the background.
///
/// Return whether the work succeeded, as for [BackgroundTriggerHandler].
typedef GeofenceEventHandler = Future<bool> Function(GeofenceEvent event);
