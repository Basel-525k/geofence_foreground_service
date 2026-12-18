// A tiny app for tool/run_device_tests.py's restart scenarios: the process
// being killed, a reboot, an app update and a revoked permission. Those end
// the app, so the handler reports through the system log instead of a test.
//
// On its first launch after install it starts the service and adds two zones
// on the location device_test.dart calls inside: "keep", and "expires" that
// ends after GEOFENCE_EXPIRY_SECONDS (default 120). Later launches change
// nothing, so opening the app does not redo the setup.

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:geofence_foreground_service/constants/geofence_event_type.dart';
import 'package:geofence_foreground_service/exports.dart';
import 'package:geofence_foreground_service/geofence_foreground_service.dart';
import 'package:geofence_foreground_service/models/zone.dart';

const _expirySeconds = int.fromEnvironment(
  'GEOFENCE_EXPIRY_SECONDS',
  defaultValue: 120,
);

@pragma('vm:entry-point')
void callbackDispatcher() {
  GeofenceForegroundService().handleTrigger(
    backgroundTriggerHandler: (zoneId, triggerType) async {
      // ignore: avoid_print
      print('SCENARIO_EVENT $zoneId:${triggerType.name}');
      return true;
    },
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const Center(
      child: Text('restart scenario', textDirection: TextDirection.ltr),
    ),
  );

  final data = Directory.systemTemp.parent.path;
  final marker = File(
    Platform.isIOS
        ? '$data/Library/restart_scenario_ready'
        : '$data/restart_scenario_ready',
  );
  if (marker.existsSync()) {
    // ignore: avoid_print
    print('SCENARIO_RELAUNCHED');
    return;
  }

  final service = GeofenceForegroundService();
  final started = await service.startGeofencingService(
    notificationChannelId: 'restart_scenario',
    contentTitle: 'Restart scenario',
    contentText: 'Watching two zones',
    callbackDispatcher: callbackDispatcher,
  );
  await service.removeAllGeoFences();
  final inside = LatLng.degree(37.4219983, -122.084);
  const triggers = [GeofenceEventType.enter, GeofenceEventType.exit];
  final added = await service.addGeofenceZones(
    zones: [
      Zone(id: 'keep', radius: 200, coordinates: [inside], triggers: triggers),
      Zone(
        id: 'expires',
        radius: 200,
        coordinates: [inside],
        triggers: triggers,
        expirationDuration: const Duration(seconds: _expirySeconds),
      ),
    ],
  );
  marker.writeAsStringSync('${DateTime.now()}');
  // ignore: avoid_print
  print('SCENARIO_READY started=$started added=$added');
}
