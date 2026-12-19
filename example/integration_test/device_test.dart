// Checks what the README promises on a real Android emulator or iOS simulator:
// real geofence transitions, the background handler, and every option.
//
// It needs a host to move the device and read system state, so run it through
// tool/run_device_tests.py rather than `flutter test` directly. Without
// --dart-define=GEOFENCE_DEVICE_TESTS=true every test is skipped.
//
// Each test that expects no event also registers a control zone that must
// fire, so a missed transition fails instead of passing silently.

import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:geofence_foreground_service/constants/geofence_event_type.dart';
import 'package:geofence_foreground_service/constants/location_update_mode.dart';
import 'package:geofence_foreground_service/exports.dart';
import 'package:geofence_foreground_service/geofence_foreground_service.dart';
import 'package:geofence_foreground_service/models/geofence_event.dart';
import 'package:geofence_foreground_service/models/notification_icon_data.dart';
import 'package:geofence_foreground_service/models/zone.dart';
import 'package:integration_test/integration_test.dart';
import 'package:permission_handler/permission_handler.dart';

import 'device_test_status.dart';

const _enabled = bool.fromEnvironment('GEOFENCE_DEVICE_TESTS');

/// Whether the Android device has network location (Wi-Fi, cell). Play services
/// checks geofences with network location only when the service does not ask
/// for GPS itself (locationUpdateMode balanced and off), and an emulator has
/// none of its own. Pass --dart-define=GEOFENCE_NETWORK_LOCATION=true on a real
/// phone, or on an emulator to have the runner fake it.
const _hasNetworkLocation = bool.fromEnvironment('GEOFENCE_NETWORK_LOCATION');
const _portName = 'geofence_device_test';

// Zones sit on [_inside]. [_outside] is about 2 km north of it.
final _inside = LatLng.degree(37.4219983, -122.084);
final _outside = LatLng.degree(37.4399983, -122.084);

// 300 m north of [_inside]: outside a 200 m circle, inside a 400 m one.
final _nearEdge = LatLng.degree(37.4246932, -122.084);

/// Where zone "slide-[step]" sits: [_inside], then 2 km further south each step.
LatLng _slidePoint(int step) =>
    LatLng.degree(37.4219983 - step * 0.018, -122.084);

/// How long the handler of a "serial-" zone works.
const _serialWork = Duration(seconds: 3);

const _eventTimeout = Duration(minutes: 4);
const _quietPeriod = Duration(seconds: 20);

@pragma('vm:entry-point')
void callbackDispatcher() {
  GeofenceForegroundService().handleEvents(
    onEvent: (geofenceEvent) async {
      final zoneId = geofenceEvent.zoneId;
      final event = '$zoneId:${geofenceEvent.type.name}';
      // ignore: avoid_print
      print('DEVICE_TEST_EVENT $event');
      final main = IsolateNameServer.lookupPortByName(_portName);
      if (main == null) return true;
      final location = geofenceEvent.location;
      Future<Object?> report(String event) async {
        final reply = ReceivePort();
        main.send([
          event,
          reply.sendPort,
          if (location != null)
            [
              location.coordinate.latitude.degrees,
              location.coordinate.longitude.degrees,
              location.accuracyMeters,
              location.timestamp.millisecondsSinceEpoch,
            ],
        ]);
        final answer = await reply.first.timeout(
          const Duration(seconds: 10),
          onTimeout: () => true,
        );
        reply.close();
        return answer;
      }

      final answer = await report(event);
      await _actInBackground(zoneId, geofenceEvent.type, report);
      if (answer == 'throw') throw StateError('the test asked to throw');
      return answer as bool;
    },
  );
}

/// What some zones' handler does to the zones, from the background isolate.
Future<void> _actInBackground(
  String zoneId,
  GeofenceEventType type,
  Future<Object?> Function(String event) report,
) async {
  final service = GeofenceForegroundService();
  if (zoneId.startsWith('slide-') && type.isEnter) {
    // A sliding window: drop the zone just reached and watch the next one.
    final next = int.parse(zoneId.split('-').last) + 1;
    final removed = await service.removeGeofenceZone(zoneId: zoneId);
    final added = await service.addGeofenceZone(
      zone: _zone('slide-$next', at: _slidePoint(next)),
    );
    await report('$zoneId:removed=$removed,added=$added');
  } else if (zoneId == 'nest-outer' && type.isEnter) {
    await service.addGeofenceZone(zone: _zone('nest-inner'));
  } else if (zoneId.startsWith('stop-')) {
    if (zoneId == 'stop-first') await service.stopGeofencingService();
    await Future<void>.delayed(_serialWork);
    await report('$zoneId:done');
  } else if (zoneId.startsWith('serial-')) {
    await Future<void>.delayed(_serialWork);
    await report('$zoneId:done');
  }
}

final _received = <String>[];

/// The location each event came with, by event.
final _locations = <String, GeofenceLocation?>{};

/// What the handler answers for an event, one entry per delivery. Default true.
final _answers = <String, List<Object>>{};

final _service = TrackedService();

int _count(String event) => _received.where((e) => e == event).length;

Future<void> _expectEvent(
  String event, {
  int times = 1,
  Duration timeout = _eventTimeout,
}) async {
  status.setStep(
    'waiting for $event${times > 1 ? ' x$times' : ''}',
    waitUpTo: timeout,
  );
  final deadline = DateTime.now().add(timeout);
  while (_count(event) < times) {
    if (DateTime.now().isAfter(deadline)) {
      fail('No "$event" (x$times) within $timeout. Received: $_received');
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

Future<void> _expectNoEventFor(String zoneId, [Duration? wait]) async {
  status.setStep(
    'checking $zoneId stays silent',
    waitUpTo: wait ?? _quietPeriod,
  );
  await Future<void>.delayed(wait ?? _quietPeriod);
  final unexpected = _received.where((e) => e.startsWith('$zoneId:'));
  expect(unexpected, isEmpty, reason: 'Received: $_received');
}

var _hostSeq = 0;

/// Asks tool/run_device_tests.py to do [command] and waits for "ok".
Future<void> _host(String command, [List<Object> args = const []]) async {
  final id = ++_hostSeq;
  final reply = File('${Directory.systemTemp.path}/host_reply_$id');
  // ignore: avoid_print
  print('@@HOST $id ${reply.path} $command ${args.join(' ')}'.trim());
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  while (!reply.existsSync()) {
    if (DateTime.now().isAfter(deadline)) fail('The host did not run $command');
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  final answer = reply.readAsStringSync().trim();
  reply.deleteSync();
  expect(answer, 'ok', reason: 'host $command ${args.join(' ')}');
}

Future<void> _moveTo(LatLng point) async {
  await _host('move', [point.latitude.degrees, point.longitude.degrees]);
  status.moved(_placeName(point));
}

/// Moves the device out of the test zones and waits until the OS knows it.
///
/// Until then it can still place the device where the last test left it, and a
/// new zone there would rightly report an enter that the next test does not
/// expect.
Future<void> _settleOutside() async {
  await _moveTo(_outside);
  _received.clear();
  expect(
    await _service.addGeofenceZone(zone: _zone('settled', at: _outside)),
    isTrue,
  );
  await _expectEvent('settled:enter');
  expect(await _service.removeGeofenceZone(zoneId: 'settled'), isTrue);
}

String _placeName(LatLng point) {
  final at =
      '${point.latitude.degrees.toStringAsFixed(5)}, '
      '${point.longitude.degrees.toStringAsFixed(5)}';
  if (point == _inside) return 'inside the test zones ($at)';
  if (point == _outside) return 'outside, 2 km north ($at)';
  if (point == _nearEdge) return 'near the edge, 300 m north ($at)';
  return at;
}

Future<bool> _start({
  String title = 'Geofence device tests',
  LocationUpdateMode mode = LocationUpdateMode.highAccuracy,
  NotificationIconData? icon,
}) => _service.startGeofencingService(
  notificationChannelId: 'geofence_device_tests',
  contentTitle: title,
  contentText: 'Running the device tests',
  serviceId: 4242,
  callbackDispatcher: callbackDispatcher,
  isInDebugMode: true,
  notificationIconData: icon,
  locationUpdateMode: mode,
);

Zone _zone(
  String id, {
  LatLng? at,
  double radius = 200,
  List<GeofenceEventType> triggers = const [
    GeofenceEventType.enter,
    GeofenceEventType.exit,
  ],
  List<GeofenceEventType>? initialTriggers,
  Duration? expirationDuration,
  Duration? dwellLoiteringDelay,
  int? notificationResponsivenessMs,
  bool repeatInitialTrigger = false,
}) => Zone(
  id: id,
  radius: radius,
  coordinates: [at ?? _inside],
  triggers: triggers,
  initialTriggers: initialTriggers,
  expirationDuration: expirationDuration,
  dwellLoiteringDelay: dwellLoiteringDelay,
  notificationResponsivenessMs: notificationResponsivenessMs,
  repeatInitialTrigger: repeatInitialTrigger,
);

void _deviceTest(
  String description,
  Future<void> Function() body, {
  bool? onlyOn,
  int minutes = 10,
}) {
  if (_enabled && onlyOn != false) status.total++;
  testWidgets(
    description,
    (tester) async {
      _received.clear();
      _answers.clear();
      _locations.clear();
      await tester.pumpWidget(const DeviceTestStatusView());
      status.startTest(description);
      var ok = false;
      try {
        await body();
        ok = true;
      } finally {
        status.endTest(ok: ok);
      }
    },
    skip: !_enabled || onlyOn == false,
    timeout: Timeout(Duration(minutes: minutes)),
  );
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Draw real frames while the tests wait, so the status screen stays live.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final port = ReceivePort();
  setUpAll(() async {
    if (!_enabled) return;
    IsolateNameServer.removePortNameMapping(_portName);
    IsolateNameServer.registerPortWithName(port.sendPort, _portName);
    port.listen((message) {
      final [event as String, reply as SendPort, ...rest] =
          message as List<Object?>;
      _received.add(event);
      _locations[event] = switch (rest) {
        [
          [final double lat, final double lng, final double? acc, final int at],
        ] =>
          GeofenceLocation(
            coordinate: LatLng.degree(lat, lng),
            accuracyMeters: acc,
            timestamp: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
          ),
        _ => null,
      };
      status.event(event);
      final queue = _answers[event];
      reply.send(queue != null && queue.isNotEmpty ? queue.removeAt(0) : true);
    });

    await _host('grant');
    final deadline = DateTime.now().add(const Duration(minutes: 1));
    while (!await Permission.locationAlways.isGranted) {
      if (DateTime.now().isAfter(deadline)) fail('Location was not granted');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    await _moveTo(_outside);
    // Registers the background callback, so any subset of the tests can run.
    expect(await _start(), isTrue);
    await _service.removeAllGeoFences();
    await _settleOutside();
  });

  tearDown(() async {
    if (!_enabled) return;
    await _service.removeAllGeoFences();
    await _settleOutside();
  });

  tearDownAll(() async {
    if (!_enabled) return;
    await _service.stopGeofencingService();
    IsolateNameServer.removePortNameMapping(_portName);
    port.close();
  });

  _deviceTest('the service starts, reports running and stops', () async {
    expect(await _service.stopGeofencingService(), isTrue);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(await _start(title: 'Device test lifecycle'), isTrue);
    expect(await _service.isForegroundServiceRunning(), isTrue);
    if (Platform.isAndroid) {
      await _host('notification_shown', ['Device test lifecycle']);
    }

    expect(await _service.stopGeofencingService(), isTrue);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(await _service.isForegroundServiceRunning(), isFalse);
    if (Platform.isAndroid) {
      await _host('notification_gone', ['Device test lifecycle']);
    }

    expect(await _start(), isTrue);
  });

  _deviceTest('the notification shows a custom title, text and icon', () async {
    expect(await _service.stopGeofencingService(), isTrue);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(
      await _start(
        title: 'Device test custom icon',
        icon: const NotificationIconData(
          resType: ResourceType.mipmap,
          resPrefix: ResourcePrefix.ic,
          name: 'launcher',
        ),
      ),
      isTrue,
    );
    await _host('notification_shown', ['Device test custom icon']);
    await _host('notification_text', ['Running the device tests']);
    await _host('notification_icon_is_app_icon', ['Device test custom icon']);
    expect(await _service.stopGeofencingService(), isTrue);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(await _start(), isTrue);
  }, onlyOn: Platform.isAndroid);

  _deviceTest(
    'a zone the device is in reports enter, then exit when it leaves',
    () async {
      await _moveTo(_inside);
      expect(await _service.addGeofenceZone(zone: _zone('initial-in')), isTrue);
      await _expectEvent('initial-in:enter');
      await _moveTo(_outside);
      await _expectEvent('initial-in:exit');
    },
  );

  _deviceTest('outside a zone there is no initial event by default, '
      'and initialTriggers [enter, exit] reports exit', () async {
    expect(await _service.addGeofenceZone(zone: _zone('quiet')), isTrue);
    expect(
      await _service.addGeofenceZone(
        zone: _zone(
          'told',
          initialTriggers: const [
            GeofenceEventType.enter,
            GeofenceEventType.exit,
          ],
        ),
      ),
      isTrue,
    );
    await _expectEvent('told:exit');
    await _expectNoEventFor('quiet');

    // Both are registered: a real crossing reports enter for each.
    await _moveTo(_inside);
    await _expectEvent('told:enter');
    await _expectEvent('quiet:enter');
    // Starting outside, the only event for "quiet" is the crossing.
    expect(_received.where((e) => e.startsWith('quiet:')), ['quiet:enter']);
  });

  _deviceTest('triggers decide which transitions are reported', () async {
    expect(
      await _service.addGeofenceZones(
        zones: [
          _zone('exit-only', triggers: const [GeofenceEventType.exit]),
          _zone('both'),
        ],
      ),
      isTrue,
    );
    await _moveTo(_inside);
    await _expectEvent('both:enter');
    await _expectNoEventFor('exit-only');
    await _moveTo(_outside);
    await _expectEvent('exit-only:exit');
    await _expectEvent('both:exit');
  });

  _deviceTest('dwell is reported after the loitering delay', () async {
    expect(
      await _service.addGeofenceZone(
        zone: _zone(
          'dwell',
          triggers: const [GeofenceEventType.dwell],
          dwellLoiteringDelay: const Duration(seconds: 15),
        ),
      ),
      isTrue,
    );
    await _moveTo(_inside);
    await _expectEvent('dwell:dwell');
  }, onlyOn: Platform.isAndroid);

  _deviceTest('iOS ignores dwell and reports enter', () async {
    expect(
      await _service.addGeofenceZone(
        zone: _zone(
          'dwell-ignored',
          triggers: const [GeofenceEventType.enter, GeofenceEventType.dwell],
          dwellLoiteringDelay: const Duration(seconds: 5),
        ),
      ),
      isTrue,
    );
    await _moveTo(_inside);
    await _expectEvent('dwell-ignored:enter');
    await Future<void>.delayed(_quietPeriod);
    expect(_count('dwell-ignored:dwell'), 0, reason: 'Received: $_received');
  }, onlyOn: Platform.isIOS);

  _deviceTest('a polygon is its covering circle, radius is ignored '
      'and polygonMarginMeters widens it', () async {
    // Two points 400 m apart east-west: a 200 m covering circle on _inside.
    final west = LatLng.degree(37.4219983, -122.086262);
    final east = LatLng.degree(37.4219983, -122.081738);
    Zone polygon(String id, double margin) => Zone(
      id: id,
      radius: 1,
      coordinates: [west, east],
      polygonMarginMeters: margin,
      initialTriggers: const [GeofenceEventType.enter, GeofenceEventType.exit],
    );

    await _moveTo(_nearEdge);
    expect(
      await _service.addGeofenceZones(
        zones: [polygon('poly-plain', 0), polygon('poly-margin', 200)],
      ),
      isTrue,
    );
    await _expectEvent('poly-plain:exit');
    await _expectEvent('poly-margin:enter');

    await _moveTo(_inside);
    await _expectEvent('poly-plain:enter');
  });

  _deviceTest(
    'a polygon larger than iOS allows is rejected only on iOS',
    () async {
      final huge = Zone(
        id: 'huge',
        radius: 1,
        coordinates: [LatLng.degree(-60, -122), LatLng.degree(60, -122)],
      );
      expect(await _service.addGeofenceZone(zone: huge), Platform.isAndroid);
    },
  );

  _deviceTest(
    'a batch with an invalid zone or a duplicate id adds nothing',
    () async {
      await _moveTo(_inside);
      expect(
        await _service.addGeofenceZones(
          zones: [_zone('atomic'), _zone('atomic-bad', radius: 0)],
        ),
        isFalse,
      );
      expect(
        await _service.addGeofenceZones(
          zones: [_zone('atomic'), _zone('atomic')],
        ),
        isFalse,
      );
      await _expectNoEventFor('atomic');

      // Control: the same zone on its own does fire.
      expect(await _service.addGeofenceZone(zone: _zone('atomic')), isTrue);
      await _expectEvent('atomic:enter');
    },
  );

  _deviceTest('the zone limit is 100 on Android and 20 on iOS', () async {
    final limit = Platform.isAndroid ? 100 : 20;
    List<Zone> far(String prefix, int count) => [
      for (var i = 0; i < count; i++)
        _zone('$prefix-$i', at: LatLng.degree(10 + i * 0.01, 10 + i * 0.01)),
    ];

    expect(
      await _service.addGeofenceZones(zones: far('over', limit + 1)),
      isFalse,
    );
    if (Platform.isAndroid) {
      // Nothing from the failed batch is left: a full batch still fits.
      expect(
        await _service.addGeofenceZones(zones: far('full', limit)),
        isTrue,
      );
    } else {
      await _service.removeAllGeoFences();
      expect(
        await _service.addGeofenceZones(zones: far('full', limit)),
        isTrue,
      );
    }
    expect(await _service.addGeofenceZone(zone: _zone('one-more')), isFalse);
  });

  _deviceTest('adding a zone with an existing id replaces it', () async {
    final far = LatLng.degree(10, 10);
    expect(
      await _service.addGeofenceZone(zone: _zone('swap', at: far)),
      isTrue,
    );
    await _moveTo(_inside);
    expect(await _service.addGeofenceZone(zone: _zone('swap')), isTrue);
    await _expectEvent('swap:enter');
  });

  _deviceTest('repeatInitialTrigger reports enter again', () async {
    expect(
      await _service.addGeofenceZones(
        zones: [_zone('again-1'), _zone('again-2'), _zone('again-3')],
      ),
      isTrue,
    );
    await _moveTo(_inside);
    for (final id in ['again-1', 'again-2', 'again-3']) {
      await _expectEvent('$id:enter');
    }

    if (Platform.isAndroid) {
      expect(await _service.addGeofenceZone(zone: _zone('again-1')), isTrue);
      await Future<void>.delayed(_quietPeriod);
      expect(_count('again-1:enter'), 1);
    }
    _received.clear();
    expect(
      await _service.addGeofenceZone(
        zone: _zone('again-1', repeatInitialTrigger: true),
      ),
      isTrue,
    );
    await _expectEvent('again-1:enter');
    expect(
      await _service.addGeofenceZones(
        zones: [
          _zone('again-2', repeatInitialTrigger: true),
          _zone('again-new', repeatInitialTrigger: true),
        ],
      ),
      isTrue,
    );
    await _expectEvent('again-2:enter');
    await _expectEvent('again-new:enter');
    await _expectNoEventFor('again-3');
    expect(_received.where((e) => e.endsWith(':exit')), isEmpty);
    for (final id in ['again-1', 'again-2', 'again-new']) {
      expect(_count('$id:enter'), 1);
    }
  });

  _deviceTest(
    'removing a zone stops its events, and an unknown id is fine',
    () async {
      expect(
        await _service.addGeofenceZones(zones: [_zone('keep'), _zone('gone')]),
        isTrue,
      );
      expect(await _service.removeGeofenceZone(zoneId: 'gone'), isTrue);
      expect(await _service.removeGeofenceZone(zoneId: 'never-added'), isTrue);
      await _moveTo(_inside);
      await _expectEvent('keep:enter');
      await _expectNoEventFor('gone');
    },
  );

  _deviceTest('removeAllGeoFences stops every zone', () async {
    expect(
      await _service.addGeofenceZones(zones: [_zone('all-1'), _zone('all-2')]),
      isTrue,
    );
    expect(await _service.removeAllGeoFences(), isTrue);
    expect(await _service.addGeofenceZone(zone: _zone('after-all')), isTrue);
    await _moveTo(_inside);
    await _expectEvent('after-all:enter');
    await _expectNoEventFor('all-1');
    await _expectNoEventFor('all-2', Duration.zero);
  });

  _deviceTest(
    'expirationDuration ends a zone on Android and is ignored on iOS',
    () async {
      expect(
        await _service.addGeofenceZones(
          zones: [
            _zone('expires', expirationDuration: const Duration(seconds: 20)),
            _zone('lasts'),
          ],
        ),
        isTrue,
      );
      status.setStep(
        'waiting for expires to expire',
        waitUpTo: const Duration(seconds: 40),
      );
      await Future<void>.delayed(const Duration(seconds: 40));
      // Events before the expiry are allowed: the location can still be the
      // previous test's for a moment after the zones are added.
      _received.clear();
      await _moveTo(_inside);
      await _expectEvent('lasts:enter');
      if (Platform.isAndroid) {
        await _expectNoEventFor('expires');
      } else {
        await _expectEvent('expires:enter');
      }
    },
  );

  _deviceTest('notificationResponsivenessMs is accepted', () async {
    await _moveTo(_inside);
    expect(
      await _service.addGeofenceZone(
        zone: _zone('responsive', notificationResponsivenessMs: 5000),
      ),
      isTrue,
    );
    await _expectEvent('responsive:enter');
  });

  for (final mode in LocationUpdateMode.values) {
    // Without the service's own frequent location request, Play services
    // checks geofences only every few minutes, so allow for that.
    final wait = mode == LocationUpdateMode.highAccuracy
        ? _eventTimeout
        : const Duration(minutes: 15);
    final checkTransitions =
        !Platform.isAndroid ||
        mode == LocationUpdateMode.highAccuracy ||
        _hasNetworkLocation;
    _deviceTest(
      checkTransitions
          ? 'transitions arrive with locationUpdateMode.${mode.name}'
          : 'locationUpdateMode.${mode.name} makes the right location request '
                '(transitions need network location; see GEOFENCE_NETWORK_LOCATION)',
      () async {
        // Later tests expect the default mode.
        addTearDown(() async {
          await _service.stopGeofencingService();
          await Future<void>.delayed(const Duration(seconds: 2));
          await _start();
        });
        expect(await _service.stopGeofencingService(), isTrue);
        await Future<void>.delayed(const Duration(seconds: 2));
        if (Platform.isAndroid) await _host('mark');
        expect(await _start(mode: mode), isTrue);
        if (Platform.isAndroid) await _host('location_request', [mode.name]);
        if (!checkTransitions) return;
        expect(
          await _service.addGeofenceZone(zone: _zone('mode-${mode.name}')),
          isTrue,
        );
        await _moveTo(_inside);
        await _expectEvent('mode-${mode.name}:enter', timeout: wait);
        await _moveTo(_outside);
        await _expectEvent('mode-${mode.name}:exit', timeout: wait);
      },
      minutes: 35,
    );
  }

  _deviceTest('invalid input resolves to false instead of throwing', () async {
    final bad = <Zone>[
      _zone('zero-radius', radius: 0),
      _zone('nan-radius', radius: double.nan),
      _zone('bad-latitude', at: LatLng.degree(91, 0)),
      _zone(' '),
      Zone(id: 'no-coordinates', radius: 100, coordinates: const []),
      Zone(
        id: 'negative-margin',
        radius: 100,
        coordinates: [_inside],
        polygonMarginMeters: -1,
      ),
    ];
    for (final zone in bad) {
      expect(
        await _service.addGeofenceZone(zone: zone),
        isFalse,
        reason: zone.id,
      );
    }
    expect(await _service.removeGeofenceZone(zoneId: ' '), isFalse);
    expect(
      await _service.startGeofencingService(
        notificationChannelId: 'x',
        contentTitle: ' ',
        contentText: 'x',
        callbackDispatcher: callbackDispatcher,
      ),
      isFalse,
    );
  });

  _deviceTest('a handler that returns false is retried on Android', () async {
    _answers['retry:enter'] = [false, true];
    expect(await _service.addGeofenceZone(zone: _zone('retry')), isTrue);
    await _moveTo(_inside);
    await _expectEvent('retry:enter', times: 2);
  }, onlyOn: Platform.isAndroid);

  _deviceTest('a handler that throws does not stop later events', () async {
    _answers['boom:enter'] = ['throw'];
    expect(await _service.addGeofenceZone(zone: _zone('boom')), isTrue);
    await _moveTo(_inside);
    await _expectEvent('boom:enter');
    await _moveTo(_outside);
    await _expectEvent('boom:exit');
  });

  _deviceTest('events carry the location of the transition', () async {
    void expectNear(String event, LatLng place) {
      final location = _locations[event];
      expect(location, isNotNull, reason: event);
      final at = location!.coordinate;
      expect(
        at.latitude.degrees,
        closeTo(place.latitude.degrees, 0.0005),
        reason: event,
      );
      expect(
        at.longitude.degrees,
        closeTo(place.longitude.degrees, 0.0005),
        reason: event,
      );
      expect(location.accuracyMeters, greaterThan(0), reason: event);
      expect(
        DateTime.now().difference(location.timestamp).abs(),
        lessThan(const Duration(minutes: 5)),
        reason: event,
      );
    }

    expect(await _service.addGeofenceZone(zone: _zone('where')), isTrue);
    await _moveTo(_inside);
    await _expectEvent('where:enter');
    expectNear('where:enter', _inside);
    await _moveTo(_outside);
    await _expectEvent('where:exit');
    expectNear('where:exit', _outside);
  });

  _deviceTest('the background handler can slide a full window of zones '
      'along, and the app sees its changes', () async {
    final limit = Platform.isAndroid ? 100 : 20;
    // Removed by the app, added again by the handler: its events must arrive.
    expect(
      await _service.addGeofenceZone(
        zone: _zone('slide-1', at: LatLng.degree(5, 5)),
      ),
      isTrue,
    );
    expect(await _service.removeGeofenceZone(zoneId: 'slide-1'), isTrue);
    expect(
      await _service.addGeofenceZones(
        zones: [
          _zone('slide-0', at: _slidePoint(0)),
          for (var i = 1; i < limit; i++)
            _zone('far-$i', at: LatLng.degree(10 + i * 0.01, 10)),
        ],
      ),
      isTrue,
    );

    for (var step = 0; step < 3; step++) {
      await _moveTo(_slidePoint(step));
      await _expectEvent('slide-$step:enter');
      await _expectEvent('slide-$step:removed=true,added=true');
    }

    // The window is still exactly full, also in the app's eyes.
    expect(await _service.addGeofenceZone(zone: _zone('over')), isFalse);
    expect(await _service.removeGeofenceZone(zoneId: 'far-1'), isTrue);
    expect(
      await _service.addGeofenceZone(
        zone: _zone('fits', at: LatLng.degree(11, 11)),
      ),
      isTrue,
    );

    // A zone the handler removed stays silent when the device comes back.
    await _moveTo(_slidePoint(0));
    await Future<void>.delayed(_quietPeriod);
    expect(_count('slide-0:enter'), 1, reason: 'Received: $_received');
  }, minutes: 20);

  _deviceTest(
    'a zone added by the background handler reports its initial state',
    () async {
      await _moveTo(_inside);
      expect(await _service.addGeofenceZone(zone: _zone('nest-outer')), isTrue);
      await _expectEvent('nest-outer:enter');
      await _expectEvent('nest-inner:enter');
    },
  );

  _deviceTest('stopping the service lets the handlers finish', () async {
    const title = 'Geofence device tests';
    expect(
      await _service.addGeofenceZones(
        zones: [_zone('stop-first'), _zone('stop-second')],
      ),
      isTrue,
    );
    await _moveTo(_inside);
    await _expectEvent('stop-first:enter');
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await _service.isForegroundServiceRunning(), isFalse);
    await _host('notification_shown', [title]);
    await _expectEvent('stop-first:done');
    await _expectEvent('stop-second:done');
    await _host('notification_gone', [title]);

    // Starting it again while it waits keeps it.
    expect(await _start(), isTrue);
    await _service.removeAllGeoFences();
    _received.clear();
    expect(await _service.addGeofenceZone(zone: _zone('stop-first')), isTrue);
    await _expectEvent('stop-first:enter');
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await _start(), isTrue);
    await _expectEvent('stop-first:done');
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(await _service.isForegroundServiceRunning(), isTrue);
    await _host('notification_shown', [title]);
  }, onlyOn: Platform.isAndroid);

  _deviceTest('handlers run one at a time', () async {
    const ids = ['serial-a', 'serial-b', 'serial-c'];
    expect(
      await _service.addGeofenceZones(zones: [for (final id in ids) _zone(id)]),
      isTrue,
    );
    await _moveTo(_inside);
    for (final id in ids) {
      await _expectEvent('$id:done');
    }
    expect(_received, hasLength(6));
    for (var i = 0; i < 6; i += 2) {
      final zoneId = _received[i].split(':').first;
      expect(_received.sublist(i, i + 2), [
        '$zoneId:enter',
        '$zoneId:done',
      ], reason: 'Received: $_received');
    }
  });

  _deviceTest('events arrive while the app is in the background', () async {
    expect(await _service.addGeofenceZone(zone: _zone('background')), isTrue);
    await _host('background');
    await _moveTo(_inside);
    await _expectEvent('background:enter');
    await _host('foreground');
  });

  _deviceTest(
    'iOS retries the initial state until there is a location fix',
    () async {
      await _host('clear_location');
      expect(
        await _service.addGeofenceZone(
          zone: _zone(
            'no-fix',
            initialTriggers: const [
              GeofenceEventType.enter,
              GeofenceEventType.exit,
            ],
          ),
        ),
        isTrue,
      );
      await Future<void>.delayed(const Duration(seconds: 4));
      // Outside is not a crossing, so only the retry can report it.
      await _moveTo(_outside);
      await _expectEvent('no-fix:exit');
    },
    onlyOn: Platform.isIOS,
  );
}
