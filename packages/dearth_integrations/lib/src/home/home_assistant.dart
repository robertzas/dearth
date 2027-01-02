import 'dart:async';
import 'dart:convert';

import 'package:meta/meta.dart';

import '../http/fetcher.dart';

/// Home Assistant (SPEC §13.8): the one WebSocket the Hub keeps to HA, the
/// doorbell rings it hears there (FR-HA-03), and the REST calls the doorbell
/// needs (the entity picker, camera snapshots).

/// "homeassistant.local:8123" → `http://homeassistant.local:8123`. Null when
/// it isn't an http(s) address. HA serves from the root, so a path is dropped.
Uri? parseHomeAssistantUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'http://$s';
  final u = Uri.tryParse(s);
  if (u == null || u.host.isEmpty || !(u.isScheme('http') || u.isScheme('https'))) return null;
  return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null);
}

/// HA's WebSocket API under [base].
Uri homeAssistantSocketUri(Uri base) => base.replace(scheme: base.isScheme('https') ? 'wss' : 'ws', path: '/api/websocket');

/// One open WebSocket to HA. The Hub's is a `dart:io` socket; tests pass
/// their own. [messages] ends when the socket closes.
abstract interface class HaChannel {
  Stream<String> get messages;
  void send(String frame);
  Future<void> close();
}

typedef HaConnect = Future<HaChannel> Function(Uri uri);

/// The doorbell rang: from a watched entity ([entityId]) or a
/// `dearth_doorbell` event an HA automation fired. [camera] is the camera
/// the event named, if any; [name] what the popup calls the door.
@immutable
class DoorbellRing {
  const DoorbellRing({this.entityId, this.camera, this.name});
  final String? entityId;
  final String? camera;
  final String? name;

  @override
  String toString() => 'DoorbellRing($entityId, $camera, $name)';
}

enum HaLinkPhase { connecting, connected, authFailed, offline }

@immutable
class HaLinkStatus {
  const HaLinkStatus(this.phase, [this.message]);
  final HaLinkPhase phase;
  final String? message;

  @override
  String toString() => 'HaLinkStatus(${phase.name}${message == null ? '' : ', $message'})';
}

/// The HA event an automation fires to ring Dearth's doorbell, with optional
/// data `camera` (a camera entity) and `name` ("Back gate").
const String kDoorbellEvent = 'dearth_doorbell';

bool _dead(String? s) => s == null || s == 'unavailable' || s == 'unknown';

/// Whether a watched entity's change from [from] to [to] is a ring. An
/// `event` entity (HA's doorbell press events) holds the time of its latest
/// event, so a new time is a press; from `unavailable` it is a restart
/// restoring the old one, not a press, but from `unknown` it is the first
/// press since the integration was set up. Button entities work the same.
/// Anything else (a binary sensor, an input boolean) rings going off → on.
/// [from] is null when the entity is first seen: never a ring.
bool doorbellRang(String entityId, String? from, String to) {
  if (from == null || _dead(to) || from == to) return false;
  final domain = entityId.split('.').first;
  if (domain == 'event' || domain == 'button' || domain == 'input_button') return from != 'unavailable';
  return from == 'off' && to == 'on';
}

/// Keeps one WebSocket to HA for the doorbell (SPEC §13.8): authenticates
/// with a long-lived token, listens for [kDoorbellEvent] events and watches
/// the [doorbells] through `subscribe_entities`, and reconnects after a drop.
/// A refused token waits [authRetry] before trying again (a fixed token
/// restarts the link at once).
class HomeAssistantLink {
  HomeAssistantLink({
    required this.connect,
    required this.base,
    required this.token,
    this.doorbells = const [],
    required this.onRing,
    this.onStatus,
    Duration Function(int attempt)? retryDelay,
    this.authRetry = const Duration(minutes: 5),
    this.handshakeTimeout = const Duration(seconds: 15),
  }) : _retryDelay = retryDelay ?? _backoff;

  final HaConnect connect;
  final Uri base;
  final String token;
  final List<String> doorbells;
  final void Function(DoorbellRing ring) onRing;
  final void Function(HaLinkStatus status)? onStatus;
  final Duration Function(int attempt) _retryDelay;
  final Duration authRetry;
  final Duration handshakeTimeout;

  static Duration _backoff(int attempt) => Duration(seconds: [2, 5, 15, 30, 60][(attempt - 1).clamp(0, 4)]);

  static const _eventsId = 1;
  static const _entitiesId = 2;

  bool _running = false;
  Future<void>? _loopFuture;
  HaChannel? _channel;
  Completer<void>? _wake;
  HaLinkStatus _status = const HaLinkStatus(HaLinkPhase.offline);
  HaLinkStatus get status => _status;

  /// Latest known state and name of each watched entity.
  final Map<String, ({String state, String? name})> _states = {};

  void _report(HaLinkStatus s) {
    _status = s;
    onStatus?.call(s);
  }

  void start() {
    if (_running) return;
    _running = true;
    _loopFuture = _loop().whenComplete(() => _loopFuture = null);
  }

  Future<void> stop() async {
    _running = false;
    final c = _wake;
    if (c != null && !c.isCompleted) c.complete();
    final channel = _channel;
    _channel = null;
    await channel?.close();
    final loop = _loopFuture;
    if (loop != null) await loop;
  }

  Future<void> _loop() async {
    var attempt = 0;
    while (_running) {
      Duration wait;
      try {
        _report(const HaLinkStatus(HaLinkPhase.connecting));
        final authed = await _session(onConnected: () => attempt = 0);
        if (!_running) break;
        if (!authed) {
          wait = authRetry;
        } else {
          attempt++;
          wait = _retryDelay(attempt);
          _report(const HaLinkStatus(HaLinkPhase.offline, 'Home Assistant closed the connection'));
        }
      } on Object catch (e) {
        if (!_running) break;
        attempt++;
        wait = _retryDelay(attempt);
        _report(HaLinkStatus(HaLinkPhase.offline, _describe(e)));
      }
      final c = _wake = Completer<void>();
      await Future.any([c.future, Future<void>.delayed(wait)]);
    }
  }

  static String _describe(Object e) {
    final s = '$e';
    if (s.contains('TimeoutException')) return 'Home Assistant didn’t answer in time';
    return 'Can’t reach Home Assistant ($s)';
  }

  /// One connection, until it closes. False when HA refused the token.
  Future<bool> _session({required void Function() onConnected}) async {
    final channel = await connect(homeAssistantSocketUri(base)).timeout(handshakeTimeout);
    if (!_running) {
      await channel.close();
      return true;
    }
    _channel = channel;
    var authed = false;
    var refused = false;
    final handshake = Completer<void>();
    final timer = Timer(handshakeTimeout, () {
      if (!handshake.isCompleted) unawaited(channel.close());
    });
    try {
      // A label to leave by: closing the channel from inside the loop would
      // wait for a done event the paused loop can't take.
      frames:
      await for (final frame in channel.messages) {
        final Object? decoded;
        try {
          decoded = jsonDecode(frame);
        } on FormatException {
          continue;
        }
        // HA may batch messages into one array (coalesce_messages).
        for (final m in decoded is List ? decoded : [decoded]) {
          if (m is! Map<String, Object?>) continue;
          switch (m['type']) {
            case 'auth_required':
              channel.send(jsonEncode({'type': 'auth', 'access_token': token}));
            case 'auth_ok':
              authed = true;
              if (!handshake.isCompleted) handshake.complete();
              onConnected();
              _report(const HaLinkStatus(HaLinkPhase.connected));
              _subscribe(channel);
            case 'auth_invalid':
              refused = true;
              if (!handshake.isCompleted) handshake.complete();
              _report(HaLinkStatus(HaLinkPhase.authFailed, 'Home Assistant refused the token${m['message'] is String ? ' (${m['message']})' : ''}'));
              break frames;
            case 'result':
              _onResult(m);
            case 'event':
              _onEvent(m);
          }
        }
      }
    } finally {
      timer.cancel();
      if (identical(_channel, channel)) {
        _channel = null;
        await channel.close();
      }
    }
    if (!authed && !refused) throw TimeoutException('no auth_ok');
    return !refused;
  }

  void _subscribe(HaChannel channel) {
    _states.clear();
    channel.send(jsonEncode({'id': _eventsId, 'type': 'subscribe_events', 'event_type': kDoorbellEvent}));
    if (doorbells.isNotEmpty) channel.send(jsonEncode({'id': _entitiesId, 'type': 'subscribe_entities', 'entity_ids': doorbells}));
  }

  void _onResult(Map<String, Object?> m) {
    if (m['success'] == true) return;
    final error = m['error'] is Map ? (m['error']! as Map)['message'] : null;
    // Only an administrator's token may listen for custom events; the
    // watched entities still work without.
    if (m['id'] == _eventsId) {
      _report(HaLinkStatus(HaLinkPhase.connected, 'Connected, but ${error ?? 'HA refused'}: $kDoorbellEvent events need an administrator’s token'));
    } else if (m['id'] == _entitiesId) {
      _report(HaLinkStatus(HaLinkPhase.connected, 'Connected, but the doorbells can’t be watched: ${error ?? 'HA refused'}'));
    }
  }

  void _onEvent(Map<String, Object?> m) {
    final event = m['event'];
    if (event is! Map<String, Object?>) return;
    if (m['id'] == _eventsId) {
      final data = event['data'] is Map ? Map<String, Object?>.from(event['data']! as Map) : const <String, Object?>{};
      String? str(String k) => data[k] is String && (data[k]! as String).trim().isNotEmpty ? (data[k]! as String).trim() : null;
      onRing(DoorbellRing(camera: str('camera'), name: str('name'), entityId: str('entity_id')));
    } else if (m['id'] == _entitiesId) {
      _onEntities(event);
    }
  }

  /// `subscribe_entities` messages: `a` adds entities with their whole
  /// state (on subscribing), `c` changes them (`+` holds what changed,
  /// `s` the new state), `r` removes them.
  void _onEntities(Map<String, Object?> e) {
    String? nameIn(Object? attrs) => attrs is Map && attrs['friendly_name'] is String ? attrs['friendly_name']! as String : null;
    if (e['a'] case final Map<String, Object?> added) {
      for (final MapEntry(:key, :value) in added.entries) {
        if (value is! Map) continue;
        _states[key] = (state: '${value['s']}', name: nameIn(value['a']));
      }
    }
    if (e['c'] case final Map<String, Object?> changed) {
      for (final MapEntry(:key, :value) in changed.entries) {
        final plus = value is Map ? value['+'] : null;
        if (plus is! Map) continue;
        final prev = _states[key];
        final name = nameIn(plus['a']) ?? prev?.name;
        final s = plus['s'];
        if (s == null) {
          if (prev != null) _states[key] = (state: prev.state, name: name);
          continue;
        }
        _states[key] = (state: '$s', name: name);
        if (doorbellRang(key, prev?.state, '$s')) onRing(DoorbellRing(entityId: key, name: name));
      }
    }
    if (e['r'] case final List<Object?> removed) {
      for (final id in removed) {
        _states.remove(id);
      }
    }
  }
}

/// An entity as HA's REST API lists it.
@immutable
class HaEntity {
  const HaEntity({required this.id, required this.name, required this.state, this.deviceClass});
  final String id;
  final String name;
  final String state;
  final String? deviceClass;

  String get domain => id.split('.').first;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'state': state, 'deviceClass': ?deviceClass};
}

/// Words that mark an entity as a likely doorbell in the picker.
final RegExp _bellWords = RegExp(r'bell|ring|chime|visitor|knock|press', caseSensitive: false);

/// Whether [e] belongs in the doorbell picker: every `event` entity (HA's
/// doorbells report presses as events), and switches or buttons whose id or
/// name sounds like a doorbell. A household has hundreds of binary sensors;
/// any other entity can still be typed in.
bool likelyDoorbell(HaEntity e) {
  if (e.domain == 'event') return true;
  if (!const {'binary_sensor', 'input_boolean', 'input_button', 'button'}.contains(e.domain)) return false;
  return e.deviceClass == 'doorbell' || _bellWords.hasMatch(e.id) || _bellWords.hasMatch(e.name);
}

/// HA's REST API with a long-lived token: the entity list for the picker and
/// camera snapshots (`camera_proxy`, resized by HA itself: SPEC §13.8).
class HomeAssistantRest {
  HomeAssistantRest(this.fetcher, {required this.base, required this.token});
  final Fetcher fetcher;
  final Uri base;
  final String token;

  static const provider = 'homeassistant';

  Map<String, String> get _auth => {'Authorization': 'Bearer $token'};

  Future<List<HaEntity>> states() async {
    final list = asArray(await fetcher.getJson(provider, base.replace(path: '/api/states'), headers: _auth));
    return [
      for (final s in list)
        if (s is Map<String, Object?> && s['entity_id'] is String)
          HaEntity(
            id: s['entity_id']! as String,
            name: (s['attributes'] is Map ? (s['attributes']! as Map)['friendly_name'] : null) as String? ?? s['entity_id']! as String,
            state: '${s['state']}',
            deviceClass: (s['attributes'] is Map ? (s['attributes']! as Map)['device_class'] : null) as String?,
          ),
    ];
  }

  /// One frame of [camera], [width] pixels wide or less: its bytes and type.
  /// Only a raster image by magic bytes is accepted; the declared header is
  /// ignored so a misconfigured or compromised HA cannot make the Hub serve
  /// HTML or SVG inline (SEC-5).
  Future<({List<int> bytes, String type})> snapshot(String camera, {int? width}) async {
    final res = await fetcher.send(
      provider,
      'GET',
      base.replace(path: '/api/camera_proxy/$camera', queryParameters: width == null ? null : {'width': '$width'}),
      headers: {..._auth, 'Accept': 'image/*'},
      retry: false,
    );
    final type = _cameraImageType(res.bodyBytes);
    if (type == null) throw ProviderException(provider, 'Camera did not return an image');
    return (bytes: res.bodyBytes, type: type);
  }
}

/// The safe raster MIME of camera bytes from magic bytes; null for anything
/// else (HTML, SVG, …), so active content never renders on the Hub origin.
String? _cameraImageType(List<int> b) {
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
  if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
  if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) return 'image/webp';
  if (b.length > 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) return 'image/gif';
  if (b.length > 12 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) {
    final brand = String.fromCharCodes(b.sublist(8, 12));
    if (brand.startsWith('avif')) return 'image/avif';
    if (brand.startsWith('heic') || brand.startsWith('heix') || brand.startsWith('mif1')) return 'image/heic';
  }
  return null;
}

/// Whether [id] looks like an entity id (`domain.object_id`).
bool isEntityId(String id) => RegExp(r'^[a-z_]+\.[a-z0-9_]+$').hasMatch(id);
