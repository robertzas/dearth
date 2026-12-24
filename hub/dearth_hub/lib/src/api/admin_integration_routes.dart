import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:shelf/shelf.dart';

import '../integrations.dart';
import 'admin_router.dart';
import 'context.dart';
import 'http_utils.dart';
import 'oauth_routes.dart';

/// Integration settings: keys and options (secrets never leave the Hub), Home
/// Assistant (SPEC §13.8, FR-HA-03), weather stations and ICS subscriptions.
void mountAdminIntegrationRoutes(AdminRouter admin, HubContext ctx) {
  admin.get('/api/admin/integrations', (Request req) async {
    final station = await ctx.integrations.setting(SettingKeys.weatherStation);
    Future<bool> has(String id, String field) async => (await ctx.integrations.secretField(id, field))?.isNotEmpty ?? false;
    return jsonOk({
      'weather': {'hasKey': await has(SecretIds.wunderground, 'apiKey'), ...station},
      'spoonacular': {'hasKey': await has(SecretIds.spoonacular, 'apiKey')},
      'themealdb': {'hasKey': await has(SecretIds.themealdb, 'apiKey')},
      // Settings → Recipes (FR-RCP-01, FR-RCP-13): keys are never sent back.
      'recipes': await () async {
        final off = await ctx.integrations.recipeSourcesOff();
        return [
          for (final source in kRecipeSources)
            {
              'id': source.id,
              'name': source.name,
              'note': source.note,
              'needsKey': source.needsKey,
              'hasKey': !source.needsKey || await has(source.id, 'apiKey'),
              'on': !off.contains(source.id),
              if (ctx.integrations.recipeQuotas[source.id] case final q?) 'quota': {'used': q.used, 'allowed': q.allowed, 'limit': q.limit},
            },
        ];
      }(),
      'google': {
        'hasClient': await has(SecretIds.googleClient, 'clientId'),
        'accounts': [
          for (final id in await ctx.integrations.googleAccounts())
            if (await ctx.vault.getJson('${SecretIds.googleAccountPrefix}$id') case final stored?)
              {
                'id': id,
                'email': stored['email'],
                // Whether the account allowed Google Tasks (list sync).
                'tasks': '${(stored['tokens'] as Map?)?['scope'] ?? ''}'.contains(GoogleTasksApi.scope),
              },
        ],
        'redirectUri': googleRedirect(ctx),
      },
      'spotify': {
        'hasClient': (await ctx.integrations.spotifyClientId()) != null,
        'connected': (await ctx.vault.getJson(SecretIds.spotifyAccount)) != null,
        'redirectUri': spotifyRedirect(ctx),
      },
      // FR-HA-03: the token is never sent back.
      'homeAssistant': await ctx.homeAssistant.describe(),
      'publicUrl': ctx.config.publicUrl,
    });
  });

  admin.put('/api/admin/integrations/<name>', (Request req, String name) async {
    final b = await readJson(req);
    String? str(String k) => (b[k] as String?)?.trim();
    switch (name) {
      case 'weather':
        if (b.containsKey('apiKey')) {
          final key = str('apiKey');
          key == null || key.isEmpty ? await ctx.vault.remove(SecretIds.wunderground) : await ctx.vault.putJson(SecretIds.wunderground, {'apiKey': key});
        }
        await ctx.integrations.putSetting(SettingKeys.weatherStation, {
          'stationId': str('stationId') ?? '',
          'useWuForecast': b['useWuForecast'] as bool? ?? true,
        });
        ctx.scheduler.runNow('weather');
      case 'spoonacular' || 'themealdb':
        final key = str('apiKey');
        key == null || key.isEmpty ? await ctx.vault.remove(name) : await ctx.vault.putJson(name, {'apiKey': key});
        ctx.recipes.clearCache();
      case 'recipes':
        final source = kRecipeSources.where((s) => s.id == str('source')).firstOrNull;
        if (source == null) throw HttpError(400, 'unknown_source');
        if (b['on'] is bool) await ctx.integrations.setRecipeSource(source.id, on: b['on']! as bool);
        if (source.needsKey && b.containsKey('apiKey')) {
          final key = str('apiKey');
          key == null || key.isEmpty ? await ctx.vault.remove(source.id) : await ctx.vault.putJson(source.id, {'apiKey': key});
        }
        ctx.recipes.clearCache();
      case 'google':
        await ctx.vault.putJson(SecretIds.googleClient, {'clientId': str('clientId'), 'clientSecret': str('clientSecret')});
      case 'spotify':
        await ctx.vault.putJson(SecretIds.spotifyClient, {'clientId': str('clientId')});
      case 'homeAssistant':
        await ctx.homeAssistant.update({for (final k in const ['url', 'token', 'doorbells', 'camera']) if (b.containsKey(k)) k: b[k]});
      default:
        throw HttpError(404, 'unknown_integration');
    }
    return jsonOk({'ok': true});
  });

  // The pickers' entities: likely doorbells and every camera.
  admin.get('/api/admin/ha/entities', (Request req) async {
    return jsonOk(await ctx.homeAssistant.entities());
  });

  // "Ring it now": every display shows the popup, as a real press would.
  admin.post('/api/admin/ha/ring', (Request req) async {
    final ring = await ctx.homeAssistant.ringNow(const DoorbellRing(name: 'Test ring'));
    return jsonOk(ring.toJson());
  });

  admin.get('/api/admin/weather/stations', (Request req) async {
    final key = await ctx.integrations.secretField(SecretIds.wunderground, 'apiKey');
    if (key == null) throw HttpError(424, 'wu_key_required', 'Add your Weather Underground API key first');
    final h = await ctx.integrations.household();
    if (h?.lat == null) throw HttpError(409, 'location_required', 'Set the household location first');
    final near = await WundergroundClient(ctx.fetcher, key).nearbyStations(h!.lat!, h.lon!);
    return jsonOk([for (final (id, name, km) in near) {'id': id, 'name': name, 'distanceKm': km}]);
  });

  admin.post('/api/admin/calendars/ics', (Request req) async {
    final b = await readJson(req);
    final url = (b['url'] as String? ?? '').trim();
    if (!RegExp(r'^(https?|webcal)://', caseSensitive: false).hasMatch(url) || (Uri.tryParse(url)?.host ?? '').isEmpty) throw HttpError(400, 'bad_url', 'Use an https:// or webcal:// link');
    final id = await ctx.kernel.create('calendar_sources', {
      'kind': 'ics',
      'name': (b['name'] as String?)?.trim().isNotEmpty ?? false ? b['name'] : 'Subscribed calendar',
      'url': url,
      'color': (b['color'] as num?)?.toInt() ?? 0xFF26A9A0,
      'writable': false,
      'default_profile_ids': b['profileIds'] ?? const [],
      'enabled': true,
    });
    ctx.scheduler.runNow('ics');
    return jsonOk({'id': id});
  });
}
