import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geofence_foreground_service/constants/geofence_event_type.dart';
import 'package:geofence_foreground_service/constants/json_keys.dart';
import 'package:geofence_foreground_service/constants/location_update_mode.dart';
import 'package:geofence_foreground_service/geofence_foreground_service_method_channel.dart';
import 'package:geofence_foreground_service/models/geofence_event.dart';
import 'package:geofence_foreground_service/models/notification_icon_data.dart';
import 'package:geofence_foreground_service/models/zone.dart';
import 'package:geofence_foreground_service/exports.dart' show LatLng;
import 'package:geofence_foreground_service/src/messages.g.dart';

// Top-level function for callback dispatcher
@pragma('vm:entry-point')
void callbackDispatcher() {
  // This is just a test callback
}

const _hostApiChannelPrefix =
    'dev.flutter.pigeon.geofence_foreground_service.GeofenceHostApi.';

const _hostApiMethods = [
  'startGeofencingService',
  'stopGeofencingService',
  'isForegroundServiceRunning',
  'addGeofence',
  'addGeoFences',
  'removeGeofence',
  'removeAllGeoFences',
];

class _HostCall {
  _HostCall(this.method, this.arguments);

  final String method;
  final List<Object?> arguments;
}

/// Answers every [GeofenceHostApi] channel with [answer], the way the native
/// side does: a one element list for a result, three elements for an error.
void _mockHostApi(
  List<_HostCall> calls,
  Object? Function(String method) answer,
) {
  const codec = GeofenceHostApi.pigeonChannelCodec;
  for (final method in _hostApiMethods) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('$_hostApiChannelPrefix$method', (
          ByteData? message,
        ) async {
          final arguments =
              codec.decodeMessage(message) as List<Object?>? ?? [];
          calls.add(_HostCall(method, arguments));
          try {
            return codec.encodeMessage(<Object?>[answer(method)]);
          } on PlatformException catch (e) {
            return codec.encodeMessage(<Object?>[e.code, e.message, e.details]);
          }
        });
  }
}

void _clearHostApi() {
  for (final method in _hostApiMethods) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('$_hostApiChannelPrefix$method', null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MethodChannelGeofenceForegroundService platform =
      MethodChannelGeofenceForegroundService();
  const readyChannel =
      'dev.flutter.pigeon.geofence_foreground_service.GeofenceBackgroundHostApi.backgroundChannelInitialized';
  const triggerChannel =
      'dev.flutter.pigeon.geofence_foreground_service.GeofenceBackgroundFlutterApi.onTrigger';
  const backgroundCodec = GeofenceBackgroundFlutterApi.pigeonChannelCodec;

  final hostCalls = <_HostCall>[];
  var readyCalls = 0;

  /// Sends a trigger the way a native `BackgroundWorker` does and returns the
  /// decoded reply: `[result]`, or `[code, message, details]` for an error.
  Future<List<Object?>?> sendTrigger(
    String zoneId,
    String? eventType, [
    LocationMessage? location,
  ]) {
    final reply = Completer<List<Object?>?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          triggerChannel,
          backgroundCodec.encodeMessage(<Object?>[zoneId, eventType, location]),
          (data) => reply.complete(
            backgroundCodec.decodeMessage(data) as List<Object?>?,
          ),
        );
    return reply.future;
  }

  _HostCall lastCall(String method) =>
      hostCalls.lastWhere((c) => c.method == method);

  setUp(() {
    hostCalls.clear();
    readyCalls = 0;

    _mockHostApi(
      hostCalls,
      (method) => method == 'isForegroundServiceRunning' ? false : true,
    );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(readyChannel, (ByteData? message) async {
          readyCalls++;
          return backgroundCodec.encodeMessage(<Object?>[null]);
        });
  });

  tearDown(() {
    _clearHostApi();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMessageHandler(readyChannel, null)
      ..setMockMessageHandler(triggerChannel, null);
  });

  test('startGeofencingService', () async {
    final result = await platform.startGeofencingService(
      notificationChannelId: 'test_channel',
      contentTitle: 'Test Service',
      contentText: 'Running in background',
      callbackDispatcher: callbackDispatcher,
    );
    expect(result, true);
  });

  test('startGeofencingService sends the location update mode', () async {
    await platform.startGeofencingService(
      notificationChannelId: 'test_channel',
      contentTitle: 'Test Service',
      contentText: 'Running in background',
      callbackDispatcher: callbackDispatcher,
      locationUpdateMode: LocationUpdateMode.off,
    );
    final request =
        lastCall('startGeofencingService').arguments.single
            as StartServiceMessage;
    expect(request.locationUpdateMode, LocationUpdateModeMessage.off);
  });

  test('startGeofencingService defaults to high accuracy', () async {
    await platform.startGeofencingService(
      notificationChannelId: 'test_channel',
      contentTitle: 'Test Service',
      contentText: 'Running in background',
      callbackDispatcher: callbackDispatcher,
    );
    final request =
        lastCall('startGeofencingService').arguments.single
            as StartServiceMessage;
    expect(request.locationUpdateMode, LocationUpdateModeMessage.highAccuracy);
    expect(request.isInDebugMode, isFalse);
    expect(request.iconData, isNull);
    expect(request.serviceId, isNull);
  });

  test('every location update mode has a message with the same name', () {
    for (final mode in LocationUpdateMode.values) {
      expect(
        LocationUpdateModeMessage.values.byName(mode.wireName).name,
        mode.name,
      );
    }
  });

  test('stopGeofencingService', () async {
    final result = await platform.stopGeofencingService();
    expect(result, true);
  });

  test('addGeofence', () async {
    final zone = Zone(
      id: 'test_zone',
      radius: 100,
      coordinates: [
        LatLng.degree(40.7128, -74.0060),
        LatLng.degree(40.7129, -74.0061),
      ],
    );
    final result = await platform.addGeofence(zone: zone);
    expect(result, true);
  });

  test('removeGeofence', () async {
    final result = await platform.removeGeofence(zoneId: 'test_zone');
    expect(result, true);
    expect(lastCall('removeGeofence').arguments, ['test_zone']);
  });

  test('removeAllGeoFences', () async {
    final result = await platform.removeAllGeoFences();
    expect(result, true);
  });

  test('isForegroundServiceRunning', () async {
    final result = await platform.isForegroundServiceRunning();
    expect(result, false);
  });

  test('startGeofencingService with custom icon', () async {
    const icon = NotificationIconData(
      resType: ResourceType.mipmap,
      resPrefix: ResourcePrefix.ic,
      name: 'launcher',
    );
    final result = await platform.startGeofencingService(
      notificationChannelId: 'test_channel',
      contentTitle: 'Test Service',
      contentText: 'Running in background',
      callbackDispatcher: callbackDispatcher,
      notificationIconData: icon,
    );
    expect(result, true);
    final iconData =
        (lastCall('startGeofencingService').arguments.single
                as StartServiceMessage)
            .iconData!;
    final json = icon.toJson();
    expect(iconData.resType, json[JsonKeys.resType]);
    expect(iconData.resPrefix, json[JsonKeys.resPrefix]);
    expect(iconData.name, json[JsonKeys.name]);
    expect(iconData.backgroundColorRgb, json[JsonKeys.backgroundColorRgb]);
  });

  test('startGeofencingService with service ID', () async {
    final result = await platform.startGeofencingService(
      notificationChannelId: 'test_channel',
      contentTitle: 'Test Service',
      contentText: 'Running in background',
      callbackDispatcher: callbackDispatcher,
      serviceId: 525600,
      isInDebugMode: true,
    );
    expect(result, true);
    final request =
        lastCall('startGeofencingService').arguments.single
            as StartServiceMessage;
    expect(request.notificationChannelId, 'test_channel');
    expect(request.contentTitle, 'Test Service');
    expect(request.contentText, 'Running in background');
    expect(request.serviceId, 525600);
    expect(request.isInDebugMode, isTrue);
  });

  void expectMatchesJson(ZoneMessage message, Zone zone) {
    final json = zone.toJson();
    expect(message.id, json[JsonKeys.id]);
    expect(message.radius, json[JsonKeys.radius]);
    expect(
      message.coordinates
          .map(
            (c) => {
              JsonKeys.latitude: c.latitude,
              JsonKeys.longitude: c.longitude,
            },
          )
          .toList(),
      json[JsonKeys.coordinates],
    );
    expect(
      message.notificationResponsivenessMs,
      json[JsonKeys.notificationResponsivenessMs],
    );
    expect(message.triggers, json[JsonKeys.fenceTriggers]);
    expect(
      message.expirationDurationMs,
      json[JsonKeys.fenceExpirationDuration],
    );
    expect(message.dwellLoiteringDelayMs, json[JsonKeys.dwellLoiteringDelay]);
    expect(message.polygonMarginMeters, json[JsonKeys.polygonMarginMeters]);
    expect(message.initialTrigger, json[JsonKeys.initialTrigger]);
  }

  test('addGeofence sends the values of the zone JSON', () async {
    final zone = Zone(
      id: 'z1',
      radius: 42,
      coordinates: [LatLng.degree(3.0, 4.0)],
    );
    await platform.addGeofence(zone: zone);
    expectMatchesJson(
      lastCall('addGeofence').arguments.single as ZoneMessage,
      zone,
    );
  });

  test('addGeofence sends every optional field', () async {
    final zone = Zone(
      id: 'full',
      radius: 75.5,
      coordinates: [LatLng.degree(1.5, 2.5), LatLng.degree(-3.25, 4)],
      notificationResponsivenessMs: 3000,
      triggers: const [GeofenceEventType.exit, GeofenceEventType.dwell],
      expirationDuration: const Duration(minutes: 1),
      dwellLoiteringDelay: const Duration(seconds: 30),
      polygonMarginMeters: 12.5,
      initialTriggers: const [GeofenceEventType.enter, GeofenceEventType.exit],
    );
    await platform.addGeofence(zone: zone);
    final message = lastCall('addGeofence').arguments.single as ZoneMessage;
    expectMatchesJson(message, zone);
    expect(message.initialTrigger, 3);
    expect(message.triggers, [2, 4]);
  });

  test('addGeofence sends an unknown initial trigger unchanged', () async {
    final zone = Zone(
      id: 'u',
      radius: 10,
      coordinates: [LatLng.degree(1, 2)],
      triggers: const [GeofenceEventType.unKnown],
      initialTrigger: GeofenceEventType.unKnown,
    );
    await platform.addGeofence(zone: zone);
    final message = lastCall('addGeofence').arguments.single as ZoneMessage;
    expectMatchesJson(message, zone);
    expect(message.initialTrigger, -1);
    expect(message.triggers, [-1]);
  });

  test('addGeoFences sends every zone in order', () async {
    final zones = [
      Zone(id: 'a', radius: 10, coordinates: [LatLng.degree(1, 2)]),
      Zone(id: 'b', radius: 20, coordinates: [LatLng.degree(3, 4)]),
    ];
    final ok = await platform.addGeoFences(zones: zones);

    expect(ok, isTrue);
    final call = hostCalls.single;
    expect(call.method, 'addGeoFences');
    final messages = (call.arguments.single as List).cast<ZoneMessage>();
    expect(messages.map((z) => z.id), ['a', 'b']);
    expectMatchesJson(messages[1], zones[1]);
  });

  test('a platform error resolves to false instead of throwing', () async {
    _mockHostApi(hostCalls, (method) {
      throw PlatformException(code: 'permission_denied');
    });

    expect(
      await platform.addGeofence(
        zone: Zone(id: 'a', radius: 10, coordinates: [LatLng.degree(1, 2)]),
      ),
      isFalse,
    );
    expect(await platform.removeAllGeoFences(), isFalse);
    expect(await platform.stopGeofencingService(), isFalse);
  });

  test('a null answer resolves to false', () async {
    _mockHostApi(hostCalls, (method) => null);

    expect(await platform.removeGeofence(zoneId: 'a'), isFalse);
    expect(await platform.isForegroundServiceRunning(), isFalse);
  });

  test('a missing native side resolves to false', () async {
    _clearHostApi();

    expect(await platform.stopGeofencingService(), isFalse);
    expect(
      await platform.addGeoFences(
        zones: [
          Zone(id: 'a', radius: 10, coordinates: [LatLng.degree(1, 2)]),
        ],
      ),
      isFalse,
    );
  });

  test(
    'startGeofencingService returns false for a non top-level callback',
    () async {
      final ok = await platform.startGeofencingService(
        notificationChannelId: 'c',
        contentTitle: 't',
        contentText: 'x',
        // A closure cannot be turned into a Flutter entry point handle.
        callbackDispatcher: () {},
      );

      expect(ok, isFalse);
      expect(hostCalls, isEmpty);
    },
  );

  test('handleTrigger reports that Dart is ready', () async {
    platform.handleTrigger(
      backgroundTriggerHandler: (zoneId, triggerType) async => true,
    );
    await pumpEventQueue();

    expect(readyCalls, 1);
  });

  test(
    'handleTrigger passes the zone and event and answers with the result',
    () async {
      final received = <String>[];
      var answer = true;
      platform.handleTrigger(
        backgroundTriggerHandler: (zoneId, triggerType) async {
          received.add('$zoneId:${triggerType.name}');
          return answer;
        },
      );

      expect(await sendTrigger('zone-a', '1'), [true]);
      answer = false;
      expect(await sendTrigger('zone-b', '2'), [false]);
      expect(received, ['zone-a:enter', 'zone-b:exit']);
    },
  );

  test('handleEvents passes the zone, event and location', () async {
    final received = <GeofenceEvent>[];
    var answer = true;
    platform.handleEvents(
      onEvent: (event) async {
        received.add(event);
        return answer;
      },
    );
    final at = DateTime.utc(2026, 12, 19, 10, 30);

    expect(
      await sendTrigger(
        'zone-a',
        '2',
        LocationMessage(
          latitude: 37.5,
          longitude: -122.25,
          timestampMs: at.millisecondsSinceEpoch,
          accuracyMeters: 12.5,
        ),
      ),
      [true],
    );
    answer = false;
    expect(await sendTrigger('zone-b', '1'), [false]);

    expect(readyCalls, 1);
    expect(received.first.zoneId, 'zone-a');
    expect(received.first.type, GeofenceEventType.exit);
    final location = received.first.location!;
    expect(location.coordinate.latitude.degrees, 37.5);
    expect(location.coordinate.longitude.degrees, -122.25);
    expect(location.timestamp, at);
    expect(location.timestamp.isUtc, isTrue);
    expect(location.accuracyMeters, 12.5);
    expect(received.last.location, isNull);
  });

  test('an event does not print where the device is', () {
    final event = GeofenceEvent(
      zoneId: 'z',
      type: GeofenceEventType.enter,
      location: GeofenceLocation(
        coordinate: LatLng.degree(37.5, -122.25),
        timestamp: DateTime.utc(2026),
      ),
    );
    expect('$event', contains('z, enter'));
    expect('$event', isNot(contains('37.5')));
    expect('$event', isNot(contains('122.25')));
  });

  test('handleTrigger still works when a trigger has a location', () async {
    final received = <String>[];
    platform.handleTrigger(
      backgroundTriggerHandler: (zoneId, triggerType) async {
        received.add('$zoneId:${triggerType.name}');
        return true;
      },
    );
    await sendTrigger(
      'z',
      '1',
      LocationMessage(latitude: 1, longitude: 2, timestampMs: 3),
    );
    expect(received, ['z:enter']);
  });

  test('handleTrigger maps the event type as before', () async {
    final received = <GeofenceEventType>[];
    platform.handleTrigger(
      backgroundTriggerHandler: (zoneId, triggerType) async {
        received.add(triggerType);
        return true;
      },
    );

    for (final eventType in ['1', '2', '4', '99', 'x']) {
      await sendTrigger('z', eventType);
    }
    expect(received, [
      GeofenceEventType.enter,
      GeofenceEventType.exit,
      GeofenceEventType.dwell,
      GeofenceEventType.unKnown,
      GeofenceEventType.unKnown,
    ]);
  });

  test(
    'handleTrigger answers false to a trigger without an event type',
    () async {
      var handlerCalls = 0;
      platform.handleTrigger(
        backgroundTriggerHandler: (zoneId, triggerType) async {
          handlerCalls++;
          return true;
        },
      );

      expect(await sendTrigger('z', null), [false]);
      expect(handlerCalls, 0);
    },
  );

  test(
    'a handler that throws is reported to the native side as an error',
    () async {
      platform.handleTrigger(
        backgroundTriggerHandler: (zoneId, triggerType) async =>
            throw StateError('boom'),
      );

      final reply = await sendTrigger('z', '1');
      expect(reply, hasLength(3));
    },
  );
}
