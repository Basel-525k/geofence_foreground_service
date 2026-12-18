// A live status screen for device_test.dart, so whoever watches the emulator or
// simulator sees which test runs, where the device is, which zones are
// registered and every event as it arrives.

import 'package:flutter/material.dart';
import 'package:geofence_foreground_service/constants/location_update_mode.dart';
import 'package:geofence_foreground_service/geofence_foreground_service.dart';
import 'package:geofence_foreground_service/models/notification_icon_data.dart';
import 'package:geofence_foreground_service/models/zone.dart';

class DeviceTestStatus extends ChangeNotifier {
  int testNumber = 0;
  int total = 0;
  String test = 'Starting';
  String step = '';
  String location = 'unknown';
  DateTime? waitingUntil;
  int passed = 0;
  int failed = 0;
  final failures = <String>[];
  final zones = <String>{};
  final events = <String>[];

  void startTest(String name) {
    testNumber++;
    test = name;
    step = '';
    waitingUntil = null;
    events.clear();
    _log('TEST $testNumber/$total: $name');
    notifyListeners();
  }

  void endTest({required bool ok}) {
    ok ? passed++ : failed++;
    if (!ok) failures.add(test);
    waitingUntil = null;
    step = ok ? 'passed' : 'FAILED';
    _log(
      '${ok ? 'PASS' : 'FAIL'} $testNumber/$total: $test '
      '(passed $passed, failed $failed)',
    );
    notifyListeners();
  }

  void setStep(String text, {Duration? waitUpTo}) {
    step = text;
    waitingUntil = waitUpTo == null ? null : DateTime.now().add(waitUpTo);
    _log('  $text');
    notifyListeners();
  }

  void moved(String where) {
    location = where;
    _log('  device moved: $where');
    notifyListeners();
  }

  void event(String event) {
    events.add('${_time(DateTime.now())}  $event');
    _log('  event: $event');
    notifyListeners();
  }

  void zonesChanged(void Function(Set<String>) change) {
    change(zones);
    notifyListeners();
  }

  static String _time(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:'
      '${t.second.toString().padLeft(2, '0')}';

  // ignore: avoid_print
  void _log(String line) => print('STATUS ${_time(DateTime.now())} $line');
}

final status = DeviceTestStatus();

/// The plugin, with every call shown on the status screen.
class TrackedService {
  final _plugin = GeofenceForegroundService();

  Future<bool> _track(
    String what,
    Future<bool> call,
    void Function() onTrue,
  ) async {
    final ok = await call;
    if (ok) status.zonesChanged((_) => onTrue());
    status.setStep('$what -> $ok');
    return ok;
  }

  Future<bool> startGeofencingService({
    required String notificationChannelId,
    required String contentTitle,
    required String contentText,
    int? serviceId,
    required void Function() callbackDispatcher,
    bool isInDebugMode = false,
    NotificationIconData? notificationIconData,
    LocationUpdateMode locationUpdateMode = LocationUpdateMode.highAccuracy,
  }) => _track(
    'start service (${locationUpdateMode.name})',
    _plugin.startGeofencingService(
      notificationChannelId: notificationChannelId,
      contentTitle: contentTitle,
      contentText: contentText,
      serviceId: serviceId,
      callbackDispatcher: callbackDispatcher,
      isInDebugMode: isInDebugMode,
      notificationIconData: notificationIconData,
      locationUpdateMode: locationUpdateMode,
    ),
    () {},
  );

  Future<bool> stopGeofencingService() =>
      _track('stop service', _plugin.stopGeofencingService(), () {});

  Future<bool> isForegroundServiceRunning() async {
    final running = await _plugin.isForegroundServiceRunning();
    status.setStep('service running: $running');
    return running;
  }

  Future<bool> addGeofenceZone({required Zone zone}) => _track(
    'add zone ${zone.id}',
    _plugin.addGeofenceZone(zone: zone),
    () => status.zones.add(zone.id),
  );

  Future<bool> addGeofenceZones({required List<Zone> zones}) => _track(
    'add ${zones.length} zones',
    _plugin.addGeofenceZones(zones: zones),
    () => status.zones.addAll(zones.map((z) => z.id)),
  );

  Future<bool> removeGeofenceZone({required String zoneId}) => _track(
    'remove zone $zoneId',
    _plugin.removeGeofenceZone(zoneId: zoneId),
    () => status.zones.remove(zoneId),
  );

  Future<bool> removeAllGeoFences() => _track(
    'remove all zones',
    _plugin.removeAllGeoFences(),
    () => status.zones.clear(),
  );
}

class DeviceTestStatusView extends StatefulWidget {
  const DeviceTestStatusView({super.key});

  @override
  State<DeviceTestStatusView> createState() => _DeviceTestStatusViewState();
}

class _DeviceTestStatusViewState extends State<DeviceTestStatusView> {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        appBar: AppBar(title: const Text('Geofence device tests')),
        body: StreamBuilder<void>(
          // Ticks once a second so the countdown moves.
          stream: Stream<void>.periodic(const Duration(seconds: 1)),
          builder: (context, _) => ListenableBuilder(
            listenable: status,
            builder: (context, _) => _content(context),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final left = status.waitingUntil?.difference(DateTime.now());
    final zones = status.zones.toList()..sort();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Test ${status.testNumber} of ${status.total}',
          style: theme.labelLarge,
        ),
        Text(status.test, style: theme.titleMedium),
        const SizedBox(height: 8),
        Text(
          'Passed ${status.passed}   Failed ${status.failed}',
          style: theme.bodyLarge?.copyWith(
            color: status.failed > 0 ? Colors.red : Colors.green,
          ),
        ),
        const Divider(),
        _row('Now', status.step),
        if (left != null && !left.isNegative)
          _row(
            'Waiting',
            'up to ${left.inMinutes}:'
                '${(left.inSeconds % 60).toString().padLeft(2, '0')} more',
          ),
        _row('Device at', status.location),
        _row(
          'Zones',
          zones.isEmpty
              ? 'none'
              : zones.length > 12
              ? '${zones.length} zones'
              : zones.join(', '),
        ),
        const Divider(),
        Text('Events this test', style: theme.titleSmall),
        if (status.events.isEmpty) const Text('none yet'),
        ...status.events.reversed.map(Text.new),
        if (status.failures.isNotEmpty) ...[
          const Divider(),
          Text('Failed so far', style: theme.titleSmall),
          ...status.failures.map(
            (f) => Text(f, style: const TextStyle(color: Colors.red)),
          ),
        ],
      ],
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 90, child: Text(label)),
        Expanded(child: Text(value)),
      ],
    ),
  );
}
