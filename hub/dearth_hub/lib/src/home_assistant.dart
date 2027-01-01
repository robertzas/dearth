import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:logging/logging.dart';

import 'connections.dart';
import 'integrations.dart';

final _log = Logger('home-assistant');

/// A doorbell ring the displays are showing.
class ActiveRing {
  ActiveRing({required this.id, required this.atMs, required this.name, this.camera, this.entityId});
  final String id;
  final int atMs;
  final String name;
  final String? camera;
  final String? entityId;

  Map<String, Object?> toJson() => {'id': id, 'atMs': atMs, 'name': name, 'camera': ?camera, 'entity': ?entityId};
}

/// Home Assistant on the Hub (SPEC §13.8): its address and token (in the
/// vault: they never reach a display), the one WebSocket for the doorbell,
/// and the rings and camera frames the displays ask for (FR-HA-03).
class HomeAssistantService {
  HomeAssistantService(this.integrations, this.connections, {HaConnect? connect, int Function()? nowMs})
      : _connect = connect ?? ioHaConnect,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Integrations integrations;
  final ConnectionHub connections;
  final HaConnect _connect;
  final int Function() _nowMs;

  /// A display closes the popup by itself after this long (the app's
  /// `DoorbellController.showFor`); a camera stays readable as long.
  static const ringFor = Duration(minutes: 2);

  /// A second press this soon after the first (or the event and the entity
  /// of one press) rings no more.
  static const repeatAfter = Duration(seconds: 10);

  HomeAssistantLink? _link;
  ActiveRing? _ring;
  ActiveRing? get ring => _ring;
  HaLinkStatus _status = const HaLinkStatus(HaLinkPhase.offline);
  HaLinkStatus get status => _status;
  int _generation = 0;
  Future<void> _serial = Future.value();
  final Set<Future<void>> _pending = {};

  /// Serializes settings changes, restarts and stops so two links can never
  /// race to become the live one (M4).
  Future<T> _locked<T>(Future<T> Function() body) {
    final next = _serial.then((_) => body());
    _serial = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// Tracks callback work so stop() waits for status writes before the Hub
  /// closes its database, and a late error is logged instead of unhandled.
  void _spawn(Future<void> Function() task) {
    late final Future<void> future;
    future = Future<void>.sync(task).catchError((Object e, StackTrace st) {
      _log.warning('Home Assistant callback failed: $e', st);
    }).whenComplete(() {
      _pending.remove(future);
    });
    _pending.add(future);
  }

  Future<void> _drainPending() async {
    while (_pending.isNotEmpty) {
      await Future.wait(List.of(_pending));
    }
  }

  /// The last status published (a synced setting: a link retrying every
  /// minute while HA is down mustn't write one each time).
  HaLinkStatus? _reported;

  // ───────────────────────────── Settings ─────────────────────────────────

  /// {url, token, doorbells, camera}, or empty when HA isn't set up.
  Future<Map<String, Object?>> settings() async => await integrations.vault.getJson(SecretIds.homeAssistant) ?? const {};

  Uri? _base(Map<String, Object?> s) => parseHomeAssistantUrl(s['url'] as String? ?? '');
  String? _token(Map<String, Object?> s) => (s['token'] as String?)?.trim().isEmpty ?? true ? null : (s['token']! as String).trim();
  List<String> _doorbells(Map<String, Object?> s) => [for (final d in s['doorbells'] as List? ?? const []) '$d'];
  String? _camera(Map<String, Object?> s) => (s['camera'] as String?)?.isEmpty ?? true ? null : s['camera']! as String;

  /// What Settings shows: everything but the token.
  Future<Map<String, Object?>> describe() async {
    final s = await settings();
    return {
      'url': _base(s)?.toString() ?? '',
      'hasToken': _token(s) != null,
      'doorbells': _doorbells(s),
      'camera': _camera(s),
      'status': {'phase': _status.phase.name, 'message': ?_status.message},
    };
  }

  /// Changes the fields [change] holds (`token: ''` removes it) and restarts
  /// the link.
  Future<void> update(Map<String, Object?> change) => _locked(() async {
        final s = {...await settings()};
        if (change.containsKey('url')) {
          final raw = (change['url'] as String? ?? '').trim();
          final url = parseHomeAssistantUrl(raw);
          if (raw.isNotEmpty && url == null) throw const FormatException('That isn’t a Home Assistant address (like http://homeassistant.local:8123)');
          s['url'] = url?.toString() ?? '';
        }
        if (change.containsKey('token')) s['token'] = (change['token'] as String? ?? '').trim();
        if (change.containsKey('doorbells')) {
          final ids = [for (final d in change['doorbells'] as List? ?? const []) '$d'.trim()];
          final bad = ids.where((d) => !isEntityId(d)).toList();
          if (bad.isNotEmpty) throw FormatException('Not an entity id: ${bad.first}');
          s['doorbells'] = ids.toSet().toList();
        }
        if (change.containsKey('camera')) {
          final cam = (change['camera'] as String? ?? '').trim();
          if (cam.isNotEmpty && !isEntityId(cam)) throw FormatException('Not an entity id: $cam');
          s['camera'] = cam;
        }
        if (_base(s) == null && _token(s) == null && _doorbells(s).isEmpty && _camera(s) == null) {
          await integrations.vault.remove(SecretIds.homeAssistant);
        } else {
          await integrations.vault.putJson(SecretIds.homeAssistant, s);
        }
        await _restart();
      });

  // ─────────────────────────────── Link ───────────────────────────────────

  Future<void> start() => restart();

  Future<void> restart() => _locked(_restart);

  Future<void> _restart() async {
    _generation++;
    final old = _link;
    _link = null;
    await old?.stop();
    await _drainPending();
    final s = await settings();
    final base = _base(s);
    final token = _token(s);
    if (base == null || token == null) {
      // Removing the configuration must not leave the last "connected"
      // status published to devices (HUB-20).
      await _publish(const HaLinkStatus(HaLinkPhase.offline, 'Not configured'));
      return;
    }
    // Fake providers (E2E, demos) never leave the machine; a test ring
    // still shows the popup.
    if (integrations.config.fakeProviders) {
      await _publish(const HaLinkStatus(HaLinkPhase.connected, 'Fake providers: rings come only from “Ring it now”'));
      return;
    }
    final generation = _generation;
    final link = _link = HomeAssistantLink(
      connect: _connect,
      base: base,
      token: token,
      doorbells: _doorbells(s),
      onRing: (r) {
        if (generation != _generation) return;
        _spawn(() => ringNow(r));
      },
      onStatus: (st) {
        if (generation != _generation) return;
        _spawn(() => _onStatus(generation, st));
      },
    );
    link.start();
  }

  Future<void> _onStatus(int generation, HaLinkStatus st) async {
    if (generation != _generation) return;
    await _publish(st);
  }

  Future<void> _publish(HaLinkStatus st) async {
    _status = st;
    if (st.phase == HaLinkPhase.connecting) return;
    final last = _reported;
    if (last != null && last.phase == st.phase && last.message == st.message) return;
    _reported = st;
    _log.info('Home Assistant: ${st.phase.name}${st.message == null ? '' : ' (${st.message})'}');
    await integrations.report('homeAssistant', ok: st.phase == HaLinkPhase.connected, message: st.message);
  }

  Future<void> stop() => _locked(() async {
        _generation++;
        final link = _link;
        _link = null;
        await link?.stop();
        await _drainPending();
      });

  // ─────────────────────────────── Rings ──────────────────────────────────

  /// Rings grown-up displays only (a child asleep in the kid room needs no
  /// doorbell, and a custom least-privilege display is treated like one);
  /// returns the ring, or the one already showing when this is a repeat of it.
  Future<ActiveRing> ringNow(DoorbellRing r) async {
    final now = _nowMs();
    final s = await settings();
    final current = _ring;
    final camera = r.camera ?? _camera(s);
    if (current != null && now - current.atMs < repeatAfter.inMilliseconds && current.camera == camera) return current;
    final ring = _ring = ActiveRing(
      id: newId(),
      atMs: now,
      name: r.name ?? 'Someone’s at the door',
      camera: camera,
      entityId: r.entityId,
    );
    _log.info('Doorbell: ${ring.name}${camera == null ? '' : ' ($camera)'}');
    connections.ephemeral(kDoorbellChannel, ring.toJson(), where: (d) => kAdultDeviceRoles.contains(d.role));
    return ring;
  }

  /// Clears the popup on every grown-up display (someone answered).
  void dismiss(String id) {
    if (_ring?.id != id) return;
    _ring = null;
    connections.ephemeral(kDoorbellChannel, {'id': id, 'dismissed': true}, where: (d) => kAdultDeviceRoles.contains(d.role));
  }

  // ────────────────────────────── Cameras ─────────────────────────────────

  final Map<String, ({int atMs, Future<({List<int> bytes, String type})> frame})> _frames = {};

  /// One frame of [camera] at most [width] wide, from HA's `camera_proxy`.
  /// Only the configured camera, or the one a showing ring named, so a
  /// display can't read every camera in the house. Frames are shared for
  /// 400 ms: every display polling at 2–4 fps costs HA one fetch.
  Future<({List<int> bytes, String type})> snapshot(String camera, {required int width}) async {
    final s = await settings();
    final now = _nowMs();
    final ring = _ring;
    final ringing = ring != null && ring.camera == camera && now - ring.atMs < ringFor.inMilliseconds;
    if (camera != _camera(s) && !ringing) throw StateError('not_allowed');
    final base = _base(s);
    final token = _token(s);
    if (base == null || token == null) throw StateError('not_connected');
    final key = '$camera@$width';
    final cached = _frames[key];
    if (cached != null && now - cached.atMs < 400) return cached.frame;
    _frames.removeWhere((_, f) => now - f.atMs > 5000);
    final frame = HomeAssistantRest(integrations.fetcher, base: base, token: token).snapshot(camera, width: width);
    _frames[key] = (atMs: now, frame: frame);
    try {
      return await frame;
    } on Object {
      _frames.remove(key);
      rethrow;
    }
  }

  /// Entities for the Settings pickers: likely doorbells and every camera.
  Future<Map<String, Object?>> entities() async {
    final s = await settings();
    final base = _base(s);
    final token = _token(s);
    if (base == null || token == null) throw StateError('Add Home Assistant’s address and token first');
    final all = await HomeAssistantRest(integrations.fetcher, base: base, token: token).states();
    int byName(HaEntity a, HaEntity b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return {
      'doorbells': [for (final e in all.where(likelyDoorbell).toList()..sort(byName)) e.toJson()],
      'cameras': [for (final e in all.where((e) => e.domain == 'camera').toList()..sort(byName)) e.toJson()],
    };
  }
}

/// The Hub's HA socket: `dart:io`, pinged every 30 s so a dead one closes.
Future<HaChannel> ioHaConnect(Uri uri) async {
  // Closed through the channel it is handed to (HomeAssistantLink.stop).
  // ignore: close_sinks
  final ws = await WebSocket.connect(uri.toString());
  ws.pingInterval = const Duration(seconds: 30);
  return _IoHaChannel(ws);
}

class _IoHaChannel implements HaChannel {
  _IoHaChannel(this._ws);
  final WebSocket _ws;

  @override
  Stream<String> get messages => _ws.where((m) => m is String).cast<String>();

  @override
  void send(String frame) => _ws.add(frame);

  @override
  Future<void> close() => _ws.close();
}
