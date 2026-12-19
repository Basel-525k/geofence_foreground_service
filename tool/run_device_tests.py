#!/usr/bin/env python3
"""Runs example/integration_test/device_test.dart on an Android emulator or an
iOS simulator and does what the test asks of the host: move the device, grant
permissions, send the app to the background and read notification state.

Usage:
  python3 -I tool/run_device_tests.py android emulator-5554
  python3 -I tool/run_device_tests.py ios <simulator udid>

The emulator or simulator must already be booted. Extra arguments go to
`flutter test`, for example `--plain-name 'dwell'`. With
`--dart-define=GEOFENCE_NETWORK_LOCATION=true` an emulator gets a fake network
location, so locationUpdateMode balanced and off are tested there too.

`scenarios` instead runs integration_test/restart_scenario.dart, a release
build on Android, through what ends the app: the process being killed,
swiping the app away, a reboot, an app update and a revoked permission on Android, and the app being
terminated on iOS:
  python3 -I tool/run_device_tests.py scenarios android emulator-5554
  python3 -I tool/run_device_tests.py scenarios ios <simulator udid>
"""
import shutil
import tempfile
import os
import re
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXAMPLE = os.path.join(ROOT, 'example')
ANDROID_PACKAGE = 'com.f2fk.geofence_foreground_service_example'
IOS_BUNDLE = 'com.f2fk.geofenceForegroundServiceExample'
ADB = os.path.expanduser('~/Library/Android/sdk/platform-tools/adb')


def run(*args, check=True):
    return subprocess.run(args, capture_output=True, text=True, check=check).stdout


class Android:
    # On a real phone, and on an emulator that needs network location, the location comes from
    # test providers that replace GPS and network location while they exist. They are removed again by restore_location().
    TEST_PROVIDERS = ['gps', 'network']

    def __init__(self, serial, network_location=False):
        self.serial = serial
        self.is_emulator = serial.startswith('emulator-')
        self.uses_test_providers = network_location or not self.is_emulator
        self.location = None
        self.marked_at = ''
        if self.uses_test_providers:
            self._use_test_providers()
        threading.Thread(target=self._pump, daemon=True).start()

    def _use_test_providers(self):
        self.adb('shell', 'appops', 'set', 'com.android.shell', 'android:mock_location', 'allow')
        for provider in self.TEST_PROVIDERS:
            self.adb('shell', 'cmd', 'location', 'providers', 'add-test-provider', provider,
                     check=False)
            self.adb('shell', 'cmd', 'location', 'providers', 'set-test-provider-enabled',
                     provider, 'true')

    def restore_location(self):
        """Gives the phone its real location back."""
        if not self.uses_test_providers:
            return
        self.location = None
        for provider in self.TEST_PROVIDERS:
            self.adb('shell', 'cmd', 'location', 'providers', 'remove-test-provider', provider,
                     check=False)
        self.adb('shell', 'appops', 'set', 'com.android.shell', 'android:mock_location',
                 'default', check=False)

    def _send_location(self, lat, lng):
        if not self.uses_test_providers:
            self.adb('emu', 'geo', 'fix', lng, lat, check=False)
            return
        for provider in self.TEST_PROVIDERS:
            command = ['shell', 'cmd', 'location', 'providers', 'set-test-provider-location',
                       provider, '--location', f'{lat},{lng}', '--accuracy', '10']
            result = subprocess.run([ADB, '-s', self.serial, *command], capture_output=True,
                                    text=True)
            if 'not a test provider' in result.stdout + result.stderr:
                # The phone dropped the fake location (seen on Samsung). Set it up again.
                print(f'@@HOST-NOTE {provider} test provider was removed; adding it again',
                      flush=True)
                self._use_test_providers()
                self.adb(*command, check=False)

    def adb(self, *args, check=True):
        return run(ADB, '-s', self.serial, *args, check=check)

    def _pump(self):
        # Play services wants a stream of fixes, not a single one.
        while True:
            location = self.location
            if location:
                self._send_location(*location)
            time.sleep(3)

    def reply(self, path, answer):
        # `adb shell` joins its arguments into one command line, so quote it as one.
        safe = answer.replace("'", '').replace('"', '')
        self.adb('shell', f"run-as {ANDROID_PACKAGE} sh -c 'echo \"{safe}\" > {path}'")

    def grant(self):
        for permission in ['ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION',
                           'ACCESS_BACKGROUND_LOCATION', 'POST_NOTIFICATIONS']:
            self.adb('shell', 'pm', 'grant', ANDROID_PACKAGE, f'android.permission.{permission}')
        self.adb('shell', 'settings', 'put', 'secure', 'location_mode', '3')
        return 'ok'

    def move(self, lat, lng):
        self.location = (lat, lng)
        self._send_location(lat, lng)
        return 'ok'

    def _notifications(self):
        dump = self.adb('shell', 'dumpsys', 'notification', '--noredact')
        records = dump.split('NotificationRecord(')[1:]
        return [r for r in records if f'pkg={ANDROID_PACKAGE}' in r.split('\n', 1)[0]]

    def _notification(self, title):
        for record in self._notifications():
            if f'android.title=String ({title})' in record:
                return record
        return None

    def notification_shown(self, *title):
        title = ' '.join(title)
        for _ in range(20):
            if self._notification(title):
                return 'ok'
            time.sleep(0.5)
        return f'no notification titled {title}'

    def notification_gone(self, *title):
        title = ' '.join(title)
        for _ in range(20):
            if not self._notification(title):
                return 'ok'
            time.sleep(0.5)
        return f'notification {title} is still shown'

    def notification_text(self, *text):
        text = ' '.join(text)
        if any(f'android.text=String ({text})' in r for r in self._notifications()):
            return 'ok'
        return f'no notification with text {text}'

    def notification_icon_is_app_icon(self, *title):
        record = self._notification(' '.join(title))
        if not record:
            return 'no such notification'
        match = re.search(r'icon=Icon\(typ=RESOURCE pkg=(\S+) id=(0x[0-9a-f]+)\)', record)
        if not match:
            return 'notification has no resource icon'
        apk = os.path.join(EXAMPLE, 'build/app/outputs/flutter-apk/app-debug.apk')
        tools = os.path.expanduser('~/Library/Android/sdk/build-tools')
        aapt2 = os.path.join(tools, sorted(os.listdir(tools))[-1], 'aapt2')
        resources = run(aapt2, 'dump', 'resources', apk)
        launcher = re.search(r'resource (0x[0-9a-f]+) mipmap/ic_launcher\b', resources)
        if match.group(1) != ANDROID_PACKAGE or not launcher:
            return f'icon {match.group(0)}'
        if int(match.group(2), 16) != int(launcher.group(1), 16):
            return f'icon {match.group(2)} is not mipmap/ic_launcher {launcher.group(1)}'
        return 'ok'

    def mark(self):
        """Remembers the device time, so location_request only reads newer requests."""
        self.marked_at = self.adb('shell', "date '+%m-%d %H:%M:%S.%3N'").strip()
        return 'ok'

    def location_request(self, mode):
        time.sleep(3)
        dump = self.adb('shell', 'dumpsys', 'activity', 'service',
                        'com.google.android.gms/com.google.android.location.internal.GoogleLocationManagerService',
                        check=False)
        # The dump keeps a history. Only requests the app itself made since the mark count;
        # Play services' own geofencer requests carry the app as WorkSource but are not the app's.
        lines = [l.strip() for l in dump.splitlines()
                 if f'+client ' in l and f'/{ANDROID_PACKAGE}/' in l and l.strip()[:18] > self.marked_at]
        if mode == 'off':
            return 'ok' if not lines else f'unexpected requests: {lines}'
        wanted = {'highAccuracy': ('HIGH_ACCURACY', '20s'), 'balanced': ('BALANCED', '1m')}[mode]
        if any(all(w in l for w in wanted) for l in lines):
            return 'ok'
        return f'no {wanted} request in {lines}'

    def background(self):
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
        return 'ok'

    def foreground(self):
        self.adb('shell', 'monkey', '-p', ANDROID_PACKAGE, '-c',
                 'android.intent.category.LAUNCHER', '1')
        return 'ok'


class IOS:
    def __init__(self, udid):
        self.udid = udid

    def reply(self, path, answer):
        with open(path, 'w') as f:
            f.write(answer)

    def grant(self):
        run('xcrun', 'simctl', 'privacy', self.udid, 'grant', 'location-always', IOS_BUNDLE)
        return 'ok'

    def move(self, lat, lng):
        run('xcrun', 'simctl', 'location', self.udid, 'set', f'{lat},{lng}')
        return 'ok'

    def clear_location(self):
        run('xcrun', 'simctl', 'location', self.udid, 'clear')
        return 'ok'

    def background(self):
        run('xcrun', 'simctl', 'launch', self.udid, 'com.apple.Preferences')
        return 'ok'

    def foreground(self):
        run('xcrun', 'simctl', 'launch', self.udid, IOS_BUNDLE)
        return 'ok'


INSIDE = ('37.4219983', '-122.084')
OUTSIDE = ('37.4399983', '-122.084')
# Where restart_scenario.dart's handler adds "next".
NEXT = ('37.4039983', '-122.084')
MAPS = 'com.google.android.apps.maps'


def build_scenario_app(platform):
    """Builds restart_scenario.dart in a copy, so example/build is left alone."""
    work = tempfile.mkdtemp(prefix='geofence_scenario_')
    copy = os.path.join(work, 'geofence_foreground_service')
    files = run('git', '-C', ROOT, 'ls-files', '--cached', '--others', '--exclude-standard').split()
    for name in files:
        source = os.path.join(ROOT, name)
        if os.path.isfile(source):
            os.makedirs(os.path.dirname(os.path.join(copy, name)), exist_ok=True)
            shutil.copy2(source, os.path.join(copy, name))
    example = os.path.join(copy, 'example')
    target = ['-t', 'integration_test/restart_scenario.dart']
    if platform == 'android':
        subprocess.run(['flutter', 'build', 'apk', '--release', *target], cwd=example, check=True,
                       stdout=subprocess.DEVNULL)
        return os.path.join(example, 'build/app/outputs/flutter-apk/app-release.apk')
    subprocess.run(['flutter', 'build', 'ios', '--simulator', '--debug', *target], cwd=example,
                   check=True, stdout=subprocess.DEVNULL)
    return os.path.join(example, 'build/ios/iphonesimulator/Runner.app')


class Scenarios:
    def __init__(self):
        self.results = []

    def check(self, name, passed, detail=''):
        self.results.append((name, passed, detail))
        print(f"@@SCENARIO {'PASS' if passed else 'FAIL'} {name} {detail}".rstrip(), flush=True)

    def wait_for(self, read_log, text, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if text in read_log():
                return True
            time.sleep(2)
        return False

    def ready(self, seconds):
        """Waits for the app's setup. False if "keep" fired already: the event that a scenario
        waits for later would then prove nothing."""
        if not self.wait_for(self.log, 'SCENARIO_READY started=true added=true', seconds):
            return False
        time.sleep(5)
        if 'SCENARIO_EVENT' in self.log():
            print('@@SCENARIO NOTE an event arrived during the setup', flush=True)
            return False
        return True


class AndroidScenarios(Scenarios):
    def __init__(self, serial, apk):
        super().__init__()
        self.device = Android(serial)
        self.apk = apk

    def log(self):
        # Only lines written since the scenario started: some phones (Samsung) do not let
        # `logcat -c` clear the log, so older runs' lines would still be there.
        return self.device.adb('logcat', '-d', '-T', self.since, '-s', 'flutter:I', check=False)

    def mark_log(self):
        self.since = self.device.adb('shell', "date '+%m-%d %H:%M:%S.000'").strip()

    def fresh_install(self):
        self.device.adb('uninstall', ANDROID_PACKAGE, check=False)
        self.device.adb('install', self.apk)
        self.device.grant()
        self.device.move(*OUTSIDE)
        if self.device.is_emulator and self.open_maps():
            # Makes the system drop the location the last run left the device at.
            time.sleep(15)
        self.device.adb('logcat', '-c', check=False)
        self.mark_log()
        self.device.foreground()
        return self.ready(90)

    def enters(self, zone, seconds=240):
        self.device.move(*INSIDE)
        return self.wait_for(self.log, f'SCENARIO_EVENT {zone}:enter', seconds)

    def registered_geofences(self):
        """How many geofences Play services holds for the app (without and with an expiry)."""
        dump = self.device.adb('shell', 'dumpsys', 'activity', 'service',
                               'com.google.android.gms/com.google.android.location.internal.'
                               'GoogleLocationManagerService', check=False)
        requests = [line for line in dump.splitlines()
                    if ANDROID_PACKAGE in line and 'GeofenceRequest(' in line]
        # The dump lists each request in more than one section.
        unique = set(re.sub(r'^.*?GeofenceRequest\(', '', line) for line in requests)
        return len(unique)

    def after_restart(self, name):
        # With the app's foreground service gone, Play services checks geofences only once the
        # device moves (activity recognition) or another app asks for location. An emulator
        # never moves, so there Google Maps is opened to ask for it.
        held = self.registered_geofences()
        self.check(f'{name}: zones are still registered with Play services', held >= 1,
                   f'({held} held)')
        if self.device.is_emulator and not self.open_maps():
            print(f'@@SCENARIO SKIP {name}: the event itself (needs a real phone that moves, or '
                  'an emulator with Google Maps)', flush=True)
            return False
        entered = self.enters('keep')
        self.check(f'{name}: zones still trigger the handler', entered)
        return entered

    def open_maps(self):
        """Makes another app ask for precise location. False if Maps is not installed."""
        if MAPS not in self.device.adb('shell', 'pm', 'list', 'packages', MAPS):
            return False
        for permission in ['ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION']:
            self.device.adb('shell', 'pm', 'grant', MAPS, f'android.permission.{permission}')
        self.device.adb('shell', 'monkey', '-p', MAPS, '-c', 'android.intent.category.LAUNCHER',
                        '1')
        return True

    def pid(self):
        return self.device.adb('shell', 'pidof', ANDROID_PACKAGE, check=False).strip()

    def kill(self):
        before = self.pid()
        self.device.adb('shell', 'am', 'crash', ANDROID_PACKAGE)
        time.sleep(5)
        # Android may start a new process for the sticky service, without the app's UI.
        after = self.pid()
        self.check('process killed: the process is gone', before != '' and before != after,
                   f'(pid {before or "none"} -> {after or "none"})')

    def killed(self):
        self.without_error_dialogs(self.killed_twice)

    def swiped(self):
        self.without_error_dialogs(self.swiped_away)

    def without_error_dialogs(self, scenario):
        # A crash dialog keeps the crashed process around until somebody closes it.
        old = self.device.adb('shell', 'settings', 'get', 'global', 'hide_error_dialogs').strip()
        self.device.adb('shell', 'settings', 'put', 'global', 'hide_error_dialogs', '1')
        try:
            scenario()
        finally:
            restore = ['delete', 'global', 'hide_error_dialogs'] if old == 'null' else [
                'put', 'global', 'hide_error_dialogs', old]
            self.device.adb('shell', 'settings', *restore)

    def killed_twice(self):
        if not self.fresh_install():
            return self.check('process killed: setup', False)
        self.kill()
        if not self.after_restart('process killed'):
            return
        self.check('process killed: the handler replaces a zone',
                   self.wait_for(self.log, 'SCENARIO_SLID removed=true added=true', 60))
        self.check('process killed: the event has a location',
                   'SCENARIO_EVENT keep:enter located=true' in self.log())
        # Android stops starting an app that crashes twice within a minute.
        time.sleep(65)
        self.kill()
        self.device.move(*NEXT)
        self.check('process killed: a zone added while the app was not running triggers',
                   self.wait_for(self.log, 'SCENARIO_EVENT next:enter', 240))

    def swiped_away(self):
        name = 'swiped away'
        if not self.fresh_install():
            return self.check(f'{name}: setup', False)
        stacks = self.device.adb('shell', 'am', 'stack', 'list')
        task = re.search(r'taskId=(\d+): ' + re.escape(ANDROID_PACKAGE), stacks)
        if not task:
            return self.check(f'{name}: the app is among the recent ones', False)
        self.device.adb('shell', 'am', 'stack', 'remove', task[1])
        gone = False
        for _ in range(15):  # takes up to 10 seconds
            time.sleep(2)
            gone = ANDROID_PACKAGE not in self.device.adb('shell', 'am', 'stack', 'list')
            if gone:
                break
        self.check(f'{name}: the app is gone from the recent ones', gone)
        if self.device.is_emulator:
            self.open_maps()
            # Phones end a swiped app as soon as its foreground service stops. An emulator keeps
            # it, so this does what they do.
            foreground = f'dumpsys activity services {ANDROID_PACKAGE} | grep -q isForeground=true'
            subprocess.Popen([ADB, '-s', self.device.serial, 'shell',
                              f'while {foreground}; do sleep 0.1; done; '
                              f'am crash {ANDROID_PACKAGE}'],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.check(f'{name}: zones still trigger the handler', self.enters('keep'))
        self.wait_for(self.log, 'SCENARIO_SLID', 60)
        self.device.move(*NEXT)
        self.check(f'{name}: a zone added after that triggers',
                   self.wait_for(self.log, 'SCENARIO_EVENT next:enter', 240))
        finished = self.wait_for(self.log, 'SCENARIO_FINISHED', 60)
        runs = self.log().count('SCENARIO_EVENT next:enter')
        self.check(f'{name}: a handler that stops the service finishes, without starting over',
                   finished and runs == 1, f'(finished: {finished}, runs: {runs})')
        time.sleep(5)
        services = self.device.adb('shell', 'dumpsys', 'activity', 'services', ANDROID_PACKAGE)
        self.check(f'{name}: the service stops after that',
                   'isForeground=true' not in services)

    def updated_and_opened(self):
        name = 'app opened right after its update'
        if not self.fresh_install():
            return self.check(f'{name}: setup', False)
        self.device.adb('install', '-r', self.apk)
        self.device.foreground()
        time.sleep(15)
        self.check_both_zones_held(name)

    def check_both_zones_held(self, name):
        held = self.registered_geofences()
        self.check(f'{name}: both zones are registered again', held == 2, f'({held} held)')

    def updated(self):
        if not self.fresh_install():
            return self.check('app update: setup', False)
        self.device.adb('install', '-r', self.apk)
        # Play services drops the app's geofences on an update, also ones registered before it
        # got to it; the plugin's receiver for MY_PACKAGE_REPLACED registers them after that. If the update broadcast is lost (Samsung,
        # with the app open during the update), the plugin restores when the app next starts.
        time.sleep(15)
        opened = False
        if self.registered_geofences() == 0:
            opened = True
            self.device.foreground()
            time.sleep(10)
        print(f'@@SCENARIO NOTE app update: needed the app to be opened: {opened}', flush=True)
        self.check_both_zones_held('app update')
        self.after_restart('app update')

    def rebooted(self):
        if not self.fresh_install():
            return self.check('reboot: setup', False)
        ready = time.time()
        # Android writes its package records (permissions included) a few seconds after a
        # change; an immediate reboot can lose them and the app then gets no boot broadcast.
        time.sleep(15)
        self.device.adb('shell', 'sync', check=False)
        self.device.adb('reboot')
        time.sleep(10)
        self.device.adb('wait-for-device')
        while self.device.adb('shell', 'getprop', 'sys.boot_completed', check=False).strip() != '1':
            time.sleep(2)
        self.device.move(*OUTSIDE)
        # "expires" ends 120 s after it was added. Restored with its full time it would
        # still be alive here; restored with the time it had left it is gone.
        time.sleep(max(0, ready + 150 - time.time()))
        self.check('reboot: zones are re-registered', self.enters('keep'))
        time.sleep(30)
        self.check('reboot: an expiring zone keeps only the time it had left',
                   'SCENARIO_EVENT expires:enter' not in self.log())

    def revoked(self):
        if not self.fresh_install():
            return self.check('permission revoked: setup', False)
        self.device.adb('shell', 'pm', 'revoke', ANDROID_PACKAGE,
                        'android.permission.ACCESS_BACKGROUND_LOCATION')
        shown = self.wait_for(lambda: self.device.notification_shown('Permission', 'Required'), 'ok', 90)
        opened = False
        if not shown:
            # The revoke kills the app. Opening it again is the other path that checks.
            opened = True
            self.device.foreground()
            shown = self.wait_for(lambda: self.device.notification_shown('Permission', 'Required'),
                                  'ok', 60)
        services = self.device.adb('shell', 'dumpsys', 'activity', 'services', ANDROID_PACKAGE)
        self.check('permission revoked: "Permission Required" is posted', shown,
                   f'(needed the app to be opened: {opened})')
        self.check('permission revoked: the service stops',
                   'GeofenceForegroundService' not in services)

    def run(self, only=()):
        for name in ['killed', 'swiped', 'updated', 'updated_and_opened', 'rebooted', 'revoked']:
            if not only or name in only:
                getattr(self, name)()
        self.device.adb('uninstall', ANDROID_PACKAGE, check=False)
        self.device.restore_location()


class IOSScenarios(Scenarios):
    def __init__(self, udid, app):
        super().__init__()
        self.device = IOS(udid)
        self.app = app
        self.log_path = os.path.join(tempfile.mkdtemp(), 'ios.log')

    def log(self):
        with open(self.log_path) as f:
            return f.read()

    def run(self):
        udid = self.device.udid
        run('xcrun', 'simctl', 'uninstall', udid, IOS_BUNDLE, check=False)
        run('xcrun', 'simctl', 'install', udid, self.app)
        self.device.grant()
        self.device.move(*OUTSIDE)
        stream = subprocess.Popen(
            ['xcrun', 'simctl', 'spawn', udid, 'log', 'stream', '--style', 'compact',
             '--predicate', 'eventMessage CONTAINS "SCENARIO_"'],
            stdout=open(self.log_path, 'w'), stderr=subprocess.STDOUT)
        try:
            run('xcrun', 'simctl', 'launch', udid, IOS_BUNDLE)
            if not self.ready(120):
                return self.check('app terminated: setup', False)
            run('xcrun', 'simctl', 'terminate', udid, IOS_BUNDLE)
            time.sleep(5)
            self.device.move(*INSIDE)
            self.check('app terminated: a region event relaunches it and runs the handler',
                       self.wait_for(self.log, 'SCENARIO_EVENT keep:enter', 240))
            self.check('app terminated: the handler replaces a zone',
                       self.wait_for(self.log, 'SCENARIO_SLID removed=true added=true', 60))
            self.check('app terminated: the event has a location',
                       'SCENARIO_EVENT keep:enter located=true' in self.log())
            run('xcrun', 'simctl', 'terminate', udid, IOS_BUNDLE)
            time.sleep(5)
            self.device.move(*NEXT)
            self.check('app terminated: a zone added while the app was not running triggers',
                       self.wait_for(self.log, 'SCENARIO_EVENT next:enter', 240))
        finally:
            stream.terminate()
            run('xcrun', 'simctl', 'uninstall', udid, IOS_BUNDLE, check=False)


def scenarios(platform, device, only=()):
    """`only` names Android scenarios to run: killed, swiped, updated,
    updated_and_opened, rebooted, revoked. Default all."""
    app = build_scenario_app(platform)
    runner = AndroidScenarios(device, app) if platform == 'android' else IOSScenarios(device, app)
    try:
        runner.run(only) if platform == 'android' else runner.run()
    finally:
        shutil.rmtree(app.split('/geofence_foreground_service/')[0], ignore_errors=True)
    failed = [r for r in runner.results if not r[1]]
    print(f'@@SCENARIOS {len(runner.results) - len(failed)} passed, {len(failed)} failed', flush=True)
    sys.exit(1 if failed else 0)


def main():
    if sys.argv[1] == 'scenarios':
        return scenarios(sys.argv[2], sys.argv[3], sys.argv[4:])
    platform, device, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
    network = '--dart-define=GEOFENCE_NETWORK_LOCATION=true' in extra
    host = Android(device, network) if platform == 'android' else IOS(device)
    command = ['flutter', 'test', 'integration_test/device_test.dart', '-d', device,
               '--dart-define=GEOFENCE_DEVICE_TESTS=true', *extra]
    try:
        sys.exit(run_suite(host, command))
    finally:
        if isinstance(host, Android):
            host.restore_location()


def run_suite(host, command):
    process = subprocess.Popen(command, cwd=EXAMPLE, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, bufsize=1)
    for line in process.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        match = re.search(r'@@HOST (\d+) (\S+) (\w+) ?(.*)$', line.rstrip())
        if not match:
            continue
        _, path, name, args = match.groups()
        try:
            answer = getattr(host, name)(*args.split())
        except Exception as error:  # report it to the test instead of hanging it
            answer = f'{name} failed: {error}'
        print(f'@@HOST-ANSWER {name} {args} -> {answer}', flush=True)
        host.reply(path, answer)
    return process.wait()


if __name__ == '__main__':
    main()
