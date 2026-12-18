// Calls the real Android and iOS implementations through the pigeon channels.
//
// Run with: flutter test integration_test/plugin_integration_test.dart
//
// These need no location permission. For a geofence trigger that runs the
// background handler end to end, see background_trigger_test.dart.

// ignore_for_file: implementation_imports

import 'package:flutter_test/flutter_test.dart';
import 'package:geofence_foreground_service/geofence_foreground_service.dart';
import 'package:geofence_foreground_service/src/messages.g.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The plugin's public methods turn every failure, a missing native side
  // included, into false. Calling the generated API directly throws instead,
  // so these tests fail if a platform stops registering it.
  testWidgets('the native side answers the generated host API', (_) async {
    expect(await GeofenceHostApi().isForegroundServiceRunning(), isFalse);
  });

  testWidgets('the public API reports that the service is not running', (
    _,
  ) async {
    expect(
      await GeofenceForegroundService().isForegroundServiceRunning(),
      isFalse,
    );
  });
}
