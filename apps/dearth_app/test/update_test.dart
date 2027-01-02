import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/update/local_adb.dart';
import 'package:dearth_app/core/update/updater.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// App updates from GitHub releases (SPEC FR-ADM-04, §15.3).
void main() {
  // The shape of GitHub's `releases/latest` (trimmed to what the app reads).
  Map<String, Object?> release(String tag, {List<String> abis = const ['arm64-v8a', 'armeabi-v7a', 'x86_64'], String body = 'Automated build.'}) => {
        'tag_name': tag,
        'body': body,
        'draft': false,
        'prerelease': false,
        'published_at': '2026-10-10T16:09:34Z',
        'assets': [
          {'name': 'dearth-${tag.substring(1)}-web.zip', 'size': 1, 'browser_download_url': 'https://example.test/web.zip'},
          for (final abi in abis)
            {
              'name': 'dearth-${tag.substring(1)}-android-$abi.apk',
              'size': 47129906,
              'digest': 'sha256:28DF25b3fca6ffaa1cbb26efb4f8b873d45615409c41a02f6b54a9d3091e3be9',
              'browser_download_url': 'https://github.com/robertzas/dearth/releases/download/$tag/dearth-${tag.substring(1)}-android-$abi.apk',
            },
        ],
      };

  group('FR-ADM-04: releases', () {
    test('releases are semantic versions; a build made anywhere else has none and never updates by itself', () {
      expect(AppVersion.tryParse('0.1.97'), const AppVersion(0, 1, 97));
      expect(AppVersion.tryParse('v1.2.3'), const AppVersion(1, 2, 3));
      expect(AppVersion.tryParse('0.1.0-dev'), isNull);
      expect(AppVersion.tryParse('0.1.0-local.edc123b-dirty'), isNull);
      expect(AppVersion.tryParse('0.1'), isNull);
      // Releases from before semantic versions: the frame ran 0.1.0-build.95.
      expect(AppVersion.tryParse('0.1.0-build.95'), const AppVersion(0, 1, 95));
      expect(const AppVersion(0, 1, 97) > AppVersion.tryParse('0.1.0-build.95')!, isTrue);
      expect(const AppVersion(0, 2, 1) > const AppVersion(0, 1, 120), isTrue);
      expect(const AppVersion(1, 0, 0) > const AppVersion(0, 9, 999), isTrue);
      expect(const AppVersion(0, 1, 97) > const AppVersion(0, 1, 97), isFalse);
    });

    test('the release picks the APK built for this device’s ABI, with its checksum', () {
      final r = AppRelease.fromGitHub(release('v0.1.97'), 'armeabi-v7a')!;
      expect(r.version, const AppVersion(0, 1, 97));
      expect('${r.version}', '0.1.97');
      expect(r.apkUrl.path, endsWith('dearth-0.1.97-android-armeabi-v7a.apk'));
      expect(r.size, 47129906);
      expect(r.sha256, '28df25b3fca6ffaa1cbb26efb4f8b873d45615409c41a02f6b54a9d3091e3be9');
      expect(AppRelease.fromGitHub(release('v0.1.97', abis: ['arm64-v8a']), 'armeabi-v7a'), isNull, reason: 'no APK for this ABI');
      expect(AppRelease.fromGitHub(release('vnext'), 'armeabi-v7a'), isNull, reason: 'not a release version');
      expect(AppRelease.fromGitHub({...release('v0.1.98'), 'draft': true}, 'armeabi-v7a'), isNull);
      expect(AppRelease.fromGitHub({...release('v0.1.98'), 'prerelease': true}, 'armeabi-v7a'), isNull);
    });

    test('every display is offered the newest release with an APK for its ABI (SPEC §15.3)', () {
      final newest = newestRelease([release('v0.1.97'), release('v0.1.100', abis: ['arm64-v8a']), release('v0.1.99'), release('v0.1.98')], 'armeabi-v7a');
      expect(newest?.version, const AppVersion(0, 1, 99), reason: '0.1.100 has no APK for this ABI');
      expect(newestRelease([{...release('v0.1.99'), 'draft': true}], 'armeabi-v7a'), isNull);
      expect(newestRelease(const [], 'armeabi-v7a'), isNull);
    });
  });

  group('§15.3: installing by itself', () {
    bool may(String mode, {bool idle = true, bool timer = false, bool? night, int minute = 12 * 60, bool privacy = false}) =>
        mayAutoInstall(mode: mode, idle: idle, timerRunning: timer, nightTime: night, minuteOfDay: minute, privacy: privacy);

    test('only when nobody is using the screen and no kitchen timer is counting down', () {
      expect(may(UpdateMode.idle), isTrue);
      expect(may(UpdateMode.idle, idle: false), isFalse);
      expect(may(UpdateMode.idle, timer: true), isFalse);
      expect(may(UpdateMode.manual), isFalse, reason: 'manual waits for a grown-up');
    });

    test('nightly waits for the night hours, or 2–5 am without a night schedule', () {
      expect(may(UpdateMode.nightly, night: false), isFalse);
      expect(may(UpdateMode.nightly, night: true), isTrue);
      expect(may(UpdateMode.nightly, night: true, idle: false), isFalse, reason: 'someone woke the night clock');
      expect(may(UpdateMode.nightly, minute: 3 * 60), isTrue);
      expect(may(UpdateMode.nightly, minute: 23 * 60), isFalse);
      expect(may(UpdateMode.nightly, minute: 5 * 60), isFalse);
    });

    test('FR-DSP-01: privacy mode is never idle, even on the night clock or screen off', () {
      expect(may(UpdateMode.idle, privacy: true), isFalse);
      expect(may(UpdateMode.nightly, night: true, privacy: true), isFalse);
      expect(may(UpdateMode.nightly, minute: 3 * 60, privacy: true), isFalse);
      expect(may(UpdateMode.idle), isTrue);
    });

    test('the download’s progress takes any number (a whole 0 broke the first download on the frame)', () {
      const s = UpdateState(phase: UpdatePhase.available);
      expect(s.copyWith(phase: UpdatePhase.downloading, progress: 0).progress, 0.0);
      expect(s.copyWith(progress: 0.5).progress, 0.5);
      expect(s.copyWith(progress: 0.5).copyWith(phase: UpdatePhase.ready, progress: null).progress, isNull);
    });

    test('the silent install runs pm in the foreground on the streamed APK, so its refusal comes back', () {
      final cmd = AppUpdater.silentInstallCommand(47129906);
      expect(cmd, 'pm install -r -S 47129906 2>&1');
      expect(cmd, isNot(contains('/data/')), reason: 'adbd as the shell user can’t read the app’s files');
      expect(cmd, isNot(contains('&;')), reason: 'adbd ends anything left behind its shell');
    });
  });

  group('§15.3: the device’s own ADB', () {
    test('runs a shell command on an adbd that lets it in', () async {
      final adbd = await _FakeAdbd.start((command) => command == 'id -u' ? '0\n' : 'unknown');
      addTearDown(adbd.close);
      expect(await LocalAdb(port: adbd.port).shell('id -u'), '0\n');
      expect(adbd.commands, ['id -u']);
    });

    test('streams a file to a command’s input, one message per OKAY, in the device’s message size', () async {
      final adbd = await _FakeAdbd.start((command) => 'Success\n', expectInput: 10000);
      addTearDown(adbd.close);
      final dir = await Directory.systemTemp.createTemp('adb');
      addTearDown(() => dir.delete(recursive: true));
      final apk = File('${dir.path}/a.apk')..writeAsBytesSync(List.generate(10000, (i) => i % 251));
      expect(await LocalAdb(port: adbd.port).execIn('pm install -r -S 10000 2>&1', apk), 'Success\n');
      expect(adbd.services, ['exec:pm install -r -S 10000 2>&1']);
      expect(adbd.input, apk.readAsBytesSync());
      expect(adbd.writes.every((n) => n <= 4096), isTrue, reason: 'the fake adbd takes 4096-byte messages');
    });

    test('gives up on an adbd that asks for authorization, and on a port with nothing on it', () async {
      final adbd = await _FakeAdbd.start((_) => '', auth: true);
      addTearDown(adbd.close);
      await expectLater(LocalAdb(port: adbd.port).shell('id -u'), throwsA(isA<AdbException>().having((e) => e.message, 'message', contains('authorization'))));
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = free.port;
      await free.close();
      await expectLater(LocalAdb(port: port).shell('id -u'), throwsA(isA<AdbException>()));
    });
  });

  testWidgets('FR-ADM-04: Settings → Updates shows a newer version, a grown-up installs it, and a frame can update nightly', (tester) async {
    final handle = tester.ensureSemantics();
    final fake = _FakeUpdater(
      UpdateState(
        phase: UpdatePhase.available,
        current: AppVersion.tryParse('0.1.0-build.95'),
        latest: AppRelease.fromGitHub(release('v0.1.97'), 'armeabi-v7a'),
        checkedAtMs: DateTime.utc(2026, 10, 10, 16).millisecondsSinceEpoch,
        silent: true,
      ),
    );
    final h = await AppHarness.demo(tester, overrides: [appUpdaterProvider.overrideWith(() => fake)]);
    h.container.read(routerProvider).go('/settings/updates');
    await h.settle();
    expect(find.textContaining('Dearth 0.1.97 is available'), findsOneWidget);
    expect(byId('updates.mode.when-i-tap'), findsOneWidget);

    await tester.tap(byId('updates.install'));
    await h.settle();
    await tester.tap(find.text('Install'));
    await h.settle();
    expect(fake.installs, 1);

    await tester.tap(byId('updates.mode.nightly'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).updates, UpdateMode.nightly);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-ADM-04 / FR-DSP-01: an automatic update never installs out of Privacy mode', (tester) async {
    final handle = tester.ensureSemantics();
    final fake = _AutoUpdater(UpdateState(
      phase: UpdatePhase.ready,
      current: AppVersion.tryParse('0.1.0-build.95'),
      latest: AppRelease.fromGitHub(release('v0.1.97'), 'armeabi-v7a'),
      silent: true,
    ));
    var night = false;
    final h = await AppHarness.demo(tester, overrides: [
      appUpdaterProvider.overrideWith(() => fake),
      isNightTimeProvider.overrideWith((ref) => night),
    ]);
    Future<void> setUpdates(String mode) async {
      final settings = h.container.read(deviceSettingsProvider);
      await h.write((w) => [w.op('devices', Session.demoDeviceId, {'settings': jsonEncode({...settings.settingsJson(), 'updates': mode})})]);
    }

    Future<void> runAuto() async {
      await tester.runAsync(fake.maybeAutoInstall);
      await h.settle();
    }

    await setUpdates(UpdateMode.idle);
    final display = h.container.read(displayProvider.notifier);
    // Control: the idle photo frame may install by itself.
    display.state = display.state.copyWith(mode: DisplayMode.screensaver, privacy: false);
    await runAuto();
    expect(fake.installs, 1);

    fake.installs = 0;
    // Privacy frame: a restart would come back to the normal household UI.
    display.enterPrivacy();
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    await runAuto();
    expect(fake.installs, 0, reason: 'Privacy mode is not idle');

    // Remembered privacy on the night clock is not idle either.
    display.exitPrivacy();
    await setUpdates(UpdateMode.nightly);
    night = true;
    h.container.invalidate(isNightTimeProvider);
    await h.settle();
    display.state = display.state.copyWith(mode: DisplayMode.night, privacy: true);
    await runAuto();
    expect(fake.installs, 0, reason: 'the night clock stays private until the PIN');

    // Control: the ordinary night clock may update nightly.
    display.state = display.state.copyWith(mode: DisplayMode.night, privacy: false);
    await runAuto();
    expect(fake.installs, 1);
    await h.shutdown();
    handle.dispose();
  });
}

class _AutoUpdater extends AppUpdater {
  _AutoUpdater(this.initial);
  final UpdateState initial;
  int installs = 0;

  @override
  UpdateState build() => initial;

  @override
  Future<void> check() async {}

  @override
  Future<void> install({bool auto = false}) async => installs++;
}

class _FakeUpdater extends AppUpdater {
  _FakeUpdater(this.initial);
  final UpdateState initial;
  int installs = 0;

  @override
  UpdateState build() => initial;

  @override
  Future<void> check() async {}

  @override
  Future<void> install({bool auto = false}) async => installs++;
}

/// An adbd on a loopback port that answers one shell command per connection.
class _FakeAdbd {
  _FakeAdbd._(this._server, this._answer, this._auth) {
    _server.listen(_serve);
  }

  static Future<_FakeAdbd> start(String Function(String command) answer, {bool auth = false, int expectInput = 0}) async =>
      _FakeAdbd._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), answer, auth).._expectInput = expectInput;

  final ServerSocket _server;
  final String Function(String) _answer;
  final bool _auth;
  final commands = <String>[];
  final services = <String>[];
  final input = <int>[];
  final writes = <int>[];
  int _expectInput = 0;

  int get port => _server.port;

  static const _cnxn = 0x4e584e43, _authCmd = 0x48545541, _open = 0x4e45504f, _okay = 0x59414b4f, _clse = 0x45534c43, _wrte = 0x45545257;

  void _serve(Socket s) {
    var buf = <int>[];
    s.listen((chunk) {
      buf = [...buf, ...chunk];
      while (buf.length >= 24) {
        final h = ByteData.sublistView(Uint8List.fromList(buf.sublist(0, 24)));
        final cmd = h.getUint32(0, Endian.little), arg0 = h.getUint32(4, Endian.little), len = h.getUint32(12, Endian.little);
        expect(h.getUint32(20, Endian.little), cmd ^ 0xffffffff);
        if (buf.length < 24 + len) return;
        final data = buf.sublist(24, 24 + len);
        expect(h.getUint32(16, Endian.little), data.fold<int>(0, (a, b) => a + b), reason: 'data checksum');
        buf = buf.sublist(24 + len);
        switch (cmd) {
          case _cnxn:
            s.add(_auth ? LocalAdb.packet(_authCmd, 1, 0, List.filled(20, 7)) : LocalAdb.packet(_cnxn, 0x01000000, 4096, utf8.encode('device::\x00')));
          case _open:
            final service = utf8.decode(data).replaceAll('\x00', '');
            services.add(service);
            final command = service.substring(service.indexOf(':') + 1);
            commands.add(command);
            s.add(LocalAdb.packet(_okay, 7, arg0, const []));
            if (_expectInput == 0) _finish(s, arg0, command);
          case _wrte:
            // pm reads exactly -S bytes, then answers.
            writes.add(len);
            input.addAll(data);
            s.add(LocalAdb.packet(_okay, 7, arg0, const []));
            if (input.length >= _expectInput) _finish(s, arg0, commands.last);
        }
      }
    }, onError: (Object _) {});
  }

  void _finish(Socket s, int local, String command) => s
    ..add(LocalAdb.packet(_wrte, 7, local, utf8.encode(_answer(command))))
    ..add(LocalAdb.packet(_clse, 7, local, const []));

  Future<void> close() => _server.close();
}
