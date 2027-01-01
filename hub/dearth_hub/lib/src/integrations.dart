import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:logging/logging.dart';

import 'config.dart';
import 'kernel.dart';
import 'storage.dart';

/// Secret ids in the vault (SPEC §9.5).
abstract final class SecretIds {
  static const wunderground = 'wu';
  static const spoonacular = 'spoonacular';
  static const themealdb = 'themealdb';
  static const recipeapi = 'recipeapi';
  static const tasty = 'tasty';
  static const googleClient = 'google:client';
  static const googleAccountPrefix = 'google:account:';
  static const spotifyClient = 'spotify:client';
  static const spotifyAccount = 'spotify:account';
  static const immichPrefix = 'immich:';
  static const homeAssistant = 'ha';
}

/// A recipe source the Hub can search (SPEC FR-RCP-01, §13.6). Only free
/// ones (owner, 2026-10-05); those that need a key work once a grown-up
/// adds it (its vault id is the source id), and any can be switched off.
typedef RecipeSourceInfo = ({String id, String name, bool needsKey, String note});

const List<RecipeSourceInfo> kRecipeSources = [
  (id: 'themealdb', name: 'TheMealDB', needsKey: false, note: 'About 700 meals from around the world, with photos'),
  (id: 'wikibooks', name: 'Wikibooks Cookbook', needsKey: false, note: 'About 3,800 community recipes, free to share (CC BY-SA)'),
  (id: 'racion', name: 'Racion', needsKey: false, note: 'Everyday home cooking with amounts per serving; 50 searches an hour'),
  (id: 'recipeapi', name: 'RecipeAPI.io', needsKey: true, note: 'About 50,000 recipes; a free key allows 500 requests a month'),
  (id: 'tasty', name: 'Tasty', needsKey: true, note: 'Photo-led recipes; a free RapidAPI key (BASIC plan) allows 500 a month'),
  (id: 'spoonacular', name: 'Spoonacular', needsKey: true, note: 'Popular recipes, diets and pairings; a free key allows about 50 points a day'),
];

/// Integration configuration, provider construction and health reporting.
final _log = Logger('integrations');

class Integrations {
  Integrations({required this.kernel, required this.vault, required this.config, required this.fetcher, this.jobs});

  final HubKernel kernel;
  final SecretVault vault;
  final HubConfig config;
  final Fetcher fetcher;

  /// The Hub's own (unsynced) state: recipe quotas and source switches.
  final JobStore? jobs;
  final Map<String, Map<String, Object?>> _status = {};
  Future<void> _serial = Future.value();

  Future<T> _locked<T>(Future<T> Function() body) {
    final next = _serial.then((_) => body());
    _serial = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  DearthDb get db => kernel.db;

  Future<Household?> household() => (db.select(db.households)..where((t) => t.id.equals(Ids.household))).getSingleOrNull();

  Future<Map<String, Object?>> setting(String key, {String scope = 'household'}) async {
    final row = await (db.select(db.settings)..where((t) => t.id.equals(Ids.setting(scope, key)))).getSingleOrNull();
    if (row == null) return const {};
    final v = jsonDecode(row.value);
    return v is Map<String, Object?> ? v : const {};
  }

  Future<void> putSetting(String key, Object? value, {String scope = 'household'}) =>
      kernel.upsert('settings', Ids.setting(scope, key), {'scope': scope, 'key': key, 'value': value});

  Future<String?> secretField(String id, String field) async => (await vault.getJson(id))?[field] as String?;

  // ─────────────────────────────── Health ──────────────────────────────────

  /// Records integration health and publishes it as a synced setting so every
  /// device's settings can show it (FR-ADM-05). The times stay on the Hub
  /// (`/api/admin/status` has them): they change with every run, and publishing
  /// them would wake every display every few minutes to show nothing new.
  Future<void> report(String name, {required bool ok, String? message, Map<String, Object?> extra = const {}}) =>
      _locked(() async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final prev = _status[name] ?? const {};
        _status[name] = {
          'ok': ok,
          'message': message,
          'lastRunMs': now,
          'lastOkMs': ok ? now : prev['lastOkMs'],
          ...extra,
        };
        await kernel.upsertChanged('settings', Ids.setting('household', _statusSetting), {
          'scope': 'household',
          'key': _statusSetting,
          'value': {for (final e in _status.entries) e.key: {...e.value}..remove('lastRunMs')..remove('lastOkMs')},
        });
      });

  static const _statusSetting = 'integrations.status';

  Map<String, Map<String, Object?>> get status => Map.unmodifiable(_status);

  // ─────────────────────────────── Weather ─────────────────────────────────

  Future<WeatherConfig?> weatherConfig() async {
    final h = await household();
    if (h == null || h.lat == null || h.lon == null) return null;
    final station = await setting(SettingKeys.weatherStation);
    return WeatherConfig(
      lat: h.lat!,
      lon: h.lon!,
      timezone: h.timezone,
      label: h.locationLabel,
      countryCode: h.countryCode,
      wuApiKey: await secretField(SecretIds.wunderground, 'apiKey'),
      stationId: (station['stationId'] as String?)?.trim(),
      useWuForecast: station['useWuForecast'] as bool? ?? true,
    );
  }

  WeatherSource weatherSource() => config.fakeProviders ? FakeWeather() : WeatherService(fetcher, contact: config.contact);

  // ─────────────────────────────── Recipes ─────────────────────────────────

  /// Every recipe source that's switched on and has what it needs, then the
  /// bundled catalog (SPEC FR-RCP-01, FR-RCP-13).
  Future<List<RecipeProvider>> recipeProviders() async {
    if (config.fakeProviders) return [CatalogRecipes()];
    await _restoreQuotas();
    final off = await recipeSourcesOff();
    final spoon = await secretField(SecretIds.spoonacular, 'apiKey');
    final meal = await secretField(SecretIds.themealdb, 'apiKey');
    final recipeApi = await secretField(SecretIds.recipeapi, 'apiKey');
    final tasty = await secretField(SecretIds.tasty, 'apiKey');
    bool on(String id) => !off.contains(id);
    return [
      if (on('spoonacular') && spoon != null && spoon.isNotEmpty) Spoonacular(fetcher, spoon, budget: _spoonBudget),
      if (on('themealdb')) TheMealDb(fetcher, apiKey: meal ?? '1'),
      if (on('wikibooks')) _wikibooks,
      if (on('racion')) _racion,
      if (on('recipeapi') && recipeApi != null && recipeApi.isNotEmpty) RecipeApiIo(fetcher, recipeApi, budget: recipeQuotas['recipeapi']),
      if (on('tasty') && tasty != null && tasty.isNotEmpty) TastyApi(fetcher, tasty, budget: recipeQuotas['tasty']),
      CatalogRecipes(),
    ];
  }

  // One of each keyless source, so Racion remembers what its headers said
  // is left this hour.
  late final WikibooksCookbook _wikibooks = WikibooksCookbook(fetcher);
  late final Racion _racion = Racion(fetcher);

  static const _sourcesState = 'recipes:sources';
  static const _quotaState = 'recipes:quota';

  /// Recipe sources a grown-up switched off.
  Future<Set<String>> recipeSourcesOff() async => {for (final s in (await jobs?.data(_sourcesState))?['off'] as List? ?? const []) '$s'};

  Future<void> setRecipeSource(String id, {required bool on}) async {
    final off = await recipeSourcesOff();
    on ? off.remove(id) : off.add(id);
    await jobs?.write(_sourcesState, data: {'off': off.toList()..sort()});
  }

  /// The monthly allowances, spread over the month and kept across restarts.
  final Map<String, QuotaBudget> recipeQuotas = {
    'recipeapi': QuotaBudget(limit: 500, period: QuotaPeriod.month),
    'tasty': QuotaBudget(limit: 500, period: QuotaPeriod.month),
  };
  Future<void>? _restoring;

  Future<void> _restoreQuotas() => _restoring ??= () async {
        final saved = await jobs?.data(_quotaState) ?? const <String, Object?>{};
        for (final MapEntry(key: id, value: budget) in recipeQuotas.entries) {
          budget.restore(saved[id] is Map<String, Object?> ? saved[id]! as Map<String, Object?> : null);
          budget.onChange = _saveQuotas;
        }
        _spoonBudget
          ..restore(saved['spoonacular'] is Map<String, Object?> ? saved['spoonacular']! as Map<String, Object?> : null)
          ..onChange = _saveQuotas;
      }();

  Future<void> _quotaFlush = Future.value();
  bool _quotaDirty = false;
  bool _quotaWriting = false;

  /// Bounded retry for a transient disk/DB failure: keep the dirty flag until
  /// a write succeeds, and back off briefly so one failed pass does not spin.
  static const _quotaMaxAttempts = 5;
  static const _quotaRetryBaseMs = 50;

  void _saveQuotas() {
    final store = jobs;
    if (store == null) return;
    _quotaDirty = true;
    if (_quotaWriting) return;
    _startQuotaFlush(store);
  }

  void _startQuotaFlush(JobStore store) {
    _quotaWriting = true;
    _quotaFlush = _drainQuotas(store);
  }

  Future<void> _drainQuotas(JobStore store) async {
    var failures = 0;
    try {
      while (_quotaDirty) {
        _quotaDirty = false;
        try {
          await store.write(_quotaState, data: {
            for (final e in recipeQuotas.entries) e.key: e.value.toJson(),
            'spoonacular': _spoonBudget.toJson(),
          });
          failures = 0;
        } on Object catch (e) {
          // Keep the dirty flag for retry; clear it only after a successful write.
          _quotaDirty = true;
          failures++;
          _log.warning('Could not persist recipe quotas (attempt $failures): $e');
          if (failures >= _quotaMaxAttempts) {
            _log.severe('Could not persist recipe quotas after $failures attempts; keeping them dirty for the next change or flush');
            break;
          }
          final delayMs = _quotaRetryBaseMs << (failures - 1);
          await Future<void>.delayed(Duration(milliseconds: delayMs > 1000 ? 1000 : delayMs));
        }
      }
    } finally {
      _quotaWriting = false;
    }
  }

  /// Waits for pending health reports and quota writes (Hub shutdown). If the
  /// background retry already exhausted its attempts while still dirty, tries
  /// one bounded pass again so a transient failure during shutdown is not lost.
  Future<void> flush() async {
    // Reports serialize on [_serial]; a queued report writing after the
    // database closes was the shutdown race (M4).
    while (true) {
      final serial = _serial;
      await serial;
      if (identical(serial, _serial)) break;
    }
    if (_quotaWriting) await _quotaFlush;
    if (!_quotaDirty) return;
    final store = jobs;
    if (store == null || _quotaWriting) return;
    _startQuotaFlush(store);
    await _quotaFlush;
  }

  final PointBudget _spoonBudget = PointBudget();
  double get spoonacularPointsUsed => _spoonBudget.used;

  // ─────────────────────────────── Google ──────────────────────────────────

  Future<GoogleOAuth?> googleOAuth() async {
    final c = await vault.getJson(SecretIds.googleClient);
    final id = c?['clientId'] as String?;
    final secret = c?['clientSecret'] as String?;
    if (id == null || secret == null || id.isEmpty) return null;
    return GoogleOAuth(fetcher, clientId: id, clientSecret: secret);
  }

  Future<List<String>> googleAccounts() async =>
      [for (final id in await vault.ids(prefix: SecretIds.googleAccountPrefix)) id.substring(SecretIds.googleAccountPrefix.length)];

  /// Token lookups in flight, by secret id. The calendar and tasks jobs run
  /// together; two refreshes of one account at once can leave the older of
  /// two rotated refresh tokens stored (Spotify rotates them), and the
  /// household signed out. Concurrent callers share one lookup instead.
  final Map<String, Future<String?>> _tokenLookups = {};

  Future<String?> _once(String key, Future<String?> Function() lookup) => _tokenLookups[key] ??= lookup().whenComplete(() {
        // A block, not an arrow: remove() returns this very future, and
        // whenComplete would wait on it, forever.
        _tokenLookups.remove(key);
      });

  /// A fresh access token for a Google account, refreshing and persisting as
  /// needed. Throws [ProviderException] with `isAuth` when reconnect is needed.
  Future<String> googleAccessToken(String accountId) async =>
      (await _once('${SecretIds.googleAccountPrefix}$accountId', () => _googleAccessToken(accountId)))!;

  Future<String> _googleAccessToken(String accountId) async {
    final secretId = '${SecretIds.googleAccountPrefix}$accountId';
    final stored = await vault.getJson(secretId);
    if (stored == null) throw ProviderException('google', 'Account $accountId not connected', status: 401);
    var tokens = OAuthTokens.fromJson(stored.obj('tokens'));
    if (tokens.expiresWithin(const Duration(minutes: 2))) {
      final oauth = await googleOAuth();
      if (oauth == null || tokens.refreshToken == null) throw ProviderException('google', 'Google client not configured', status: 401);
      try {
        tokens = await oauth.refresh(tokens.refreshToken!);
      } on ProviderException catch (e) {
        // `invalid_grant`: the sign-in was revoked or ran out.
        if (e.status == 400) throw ProviderException('google', 'Google sign-in ran out', status: 401, body: e.body);
        rethrow;
      }
      await vault.putJson(secretId, {...stored, 'tokens': tokens.toJson()});
    }
    return tokens.accessToken;
  }

  // ─────────────────────────────── Spotify ─────────────────────────────────

  Future<String?> spotifyClientId() => secretField(SecretIds.spotifyClient, 'clientId');

  Future<String?> spotifyAccessToken() => _once(SecretIds.spotifyAccount, _spotifyAccessToken);

  Future<String?> _spotifyAccessToken() async {
    final stored = await vault.getJson(SecretIds.spotifyAccount);
    if (stored == null) return null;
    var tokens = OAuthTokens.fromJson(stored.obj('tokens'));
    if (tokens.expiresWithin(const Duration(minutes: 2))) {
      final clientId = await spotifyClientId();
      if (clientId == null || tokens.refreshToken == null) return null;
      tokens = await SpotifyAuth(fetcher, clientId: clientId).refresh(tokens.refreshToken!);
      await vault.putJson(SecretIds.spotifyAccount, {...stored, 'tokens': tokens.toJson()});
    }
    return tokens.accessToken;
  }

  /// OAuth redirect base: the public HTTPS origin when configured.
  String? get publicOrigin => config.publicUrl;
}
