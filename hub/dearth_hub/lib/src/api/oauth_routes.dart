import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../integrations.dart';
import 'admin_router.dart';
import 'context.dart';
import 'http_utils.dart';

/// Google and Spotify sign-in (SPEC §13.2, §13.7), what a Google account can
/// be asked for, and Google's calendar webhook. The callbacks and the webhook
/// are public: a browser or Google calls them, so they check the OAuth state
/// or the channel token instead.
void mountOAuthRoutes(Router r, AdminRouter admin, HubContext ctx) {
  admin.get('/api/admin/oauth/google/start', (Request req) async {
    return jsonOk(await _startGoogle(ctx, req.url.queryParameters['purpose'] ?? 'calendar'));
  });

  // FR-CAL-04: the shared "Family" Google calendar. Made at once when the
  // account already allowed it, else after one more Google consent (the
  // reply carries its URL, like /oauth/google/start).
  admin.post('/api/admin/calendars/google/family', (Request req) async {
    final b = await readJson(req);
    final accounts = await ctx.integrations.googleAccounts();
    final account = b['account'] is String && accounts.contains(b['account']) ? b['account']! as String : accounts.firstOrNull;
    if (account == null) throw HttpError(424, 'google_required', 'Connect a Google account first');
    final share = [for (final e in b['share'] is List ? b['share']! as List : const []) if (e is String && e.contains('@')) e.trim()];
    final move = b['move'] == true;
    final stored = await ctx.vault.getJson('${SecretIds.googleAccountPrefix}$account');
    final granted = '${(stored?['tokens'] as Map?)?['scope'] ?? ''}';
    if (granted.contains(GoogleOAuth.appCalendarsScope) && (share.isEmpty || granted.contains(GoogleOAuth.sharingScope))) {
      try {
        return jsonOk({'created': true, ...await ctx.google.createFamilyCalendar(account: account, share: share, move: move)});
      } on ProviderException catch (e) {
        if (!e.isAuth) throw HttpError(502, 'google_failed', e.message);
        // A revoked permission: ask again.
      }
    }
    return jsonOk({
      'created': false,
      ...await _startGoogle(ctx, 'family', loginHint: account, extra: {'share': share, 'move': move}, sharing: share.isNotEmpty),
    });
  });

  admin.post('/api/admin/oauth/google/complete', (Request req) async {
    final q = pastedRedirect((await readJson(req))['url'] as String? ?? '');
    _pastedError(q['error']);
    return jsonOk(await _finishGoogle(ctx, q['code'], q['state']));
  });

  r.get('/api/oauth/google/callback', (Request req) async {
    final q = req.url.queryParameters;
    if (q['error'] != null) return htmlPage('Google sign-in cancelled', q['error']!, ok: false);
    try {
      final res = await _finishGoogle(ctx, q['code'], q['state']);
      if (res['family'] case {'shared': final List<Object?> shared}) {
        final who = shared.isEmpty ? '' : ' and shared it with ${shared.join(' and ')}';
        return htmlPage('Family calendar made', 'Dearth made a “Family” calendar in ${res['email']}’s Google Calendar$who. Events added on the wall land there. You can close this tab.');
      }
      return htmlPage('Google connected', 'Signed in as ${res['email']}. You can close this tab — your calendars and lists sync with Dearth in a moment.');
    } on HttpError catch (e) {
      return htmlPage('Google connection failed', e.message ?? e.code, ok: false);
    }
  });

  admin.delete('/api/admin/google/<account>', (Request req, String account) async {
    await ctx.vault.remove('${SecretIds.googleAccountPrefix}$account');
    final db = ctx.kernel.db;
    final sources = await (db.select(db.calendarSources)..where((t) => t.accountId.equals(account))).get();
    for (final s in sources) {
      await ctx.kernel.upsert('calendar_sources', s.id, {'enabled': false, 'status': 'disconnected'});
    }
    return jsonOk({'ok': true});
  });

  admin.get('/api/admin/oauth/spotify/start', (Request req) async {
    final clientId = await ctx.integrations.spotifyClientId();
    if (clientId == null) throw HttpError(424, 'spotify_client_required', 'Add your Spotify client ID first');
    final state = randomToken(bytes: 16);
    final verifier = pkceVerifier();
    final redirect = spotifyRedirect(ctx);
    ctx.oauthStates[state] = {'provider': 'spotify', 'verifier': verifier, 'redirect': redirect, 'createdMs': DateTime.now().millisecondsSinceEpoch};
    final url = SpotifyAuth(ctx.fetcher, clientId: clientId).authorizationUrl(redirectUri: redirect, state: state, codeChallenge: pkceChallenge(verifier));
    return jsonOk({'url': url.toString(), 'mode': ctx.config.hasHttpsPublicUrl ? 'callback' : 'paste', 'redirectUri': redirect});
  });

  admin.post('/api/admin/oauth/spotify/complete', (Request req) async {
    final q = pastedRedirect((await readJson(req))['url'] as String? ?? '');
    _pastedError(q['error']);
    await _finishSpotify(ctx, q['code'], q['state']);
    return jsonOk({'ok': true});
  });

  r.get('/api/oauth/spotify/callback', (Request req) async {
    final q = req.url.queryParameters;
    try {
      await _finishSpotify(ctx, q['code'], q['state']);
      return htmlPage('Spotify connected', 'You can close this tab and add Spotify songs to the music box.');
    } on HttpError catch (e) {
      return htmlPage('Spotify connection failed', e.message ?? e.code, ok: false);
    }
  });

  r.post('/api/webhooks/google/calendar', (Request req) async {
    final ok = await ctx.google.webhook(
      channelId: req.headers['x-goog-channel-id'] ?? '',
      token: req.headers['x-goog-channel-token'] ?? '',
    );
    return Response(ok ? 200 : 404);
  });
}

/// A Google consent URL for [purpose] (SPEC §13.2). [extra] rides along in
/// the OAuth state to the finish.
Future<Map<String, Object?>> _startGoogle(HubContext ctx, String purpose, {String? loginHint, Map<String, Object?> extra = const {}, bool sharing = false}) async {
  final oauth = await ctx.integrations.googleOAuth();
  if (oauth == null) throw HttpError(424, 'google_client_required', 'Add your Google OAuth client ID and secret first');
  final state = randomToken(bytes: 16);
  final verifier = pkceVerifier();
  final redirect = googleRedirect(ctx);
  ctx.oauthStates[state] = {...extra, 'provider': 'google', 'verifier': verifier, 'purpose': purpose, 'redirect': redirect, 'createdMs': DateTime.now().millisecondsSinceEpoch};
  // Incremental consent: a purpose adds its scope to the calendar ones.
  final scopes = [
    ...GoogleOAuth.calendarScopes,
    if (purpose == 'photos') GoogleOAuth.photosPickerScope,
    if (purpose == 'tasks') GoogleTasksApi.scope,
    if (purpose == 'family') GoogleOAuth.appCalendarsScope,
    if (purpose == 'family' && sharing) GoogleOAuth.sharingScope,
  ];
  final url = oauth.authorizationUrl(redirectUri: redirect, state: state, scopes: scopes, codeChallenge: pkceChallenge(verifier), loginHint: loginHint);
  return {'url': url.toString(), 'mode': ctx.config.hasHttpsPublicUrl ? 'callback' : 'paste', 'redirectUri': redirect};
}

/// Where Google sends the browser back: the callback on an https Hub, else an
/// address nothing serves, pasted back by hand (SPEC §13.2).
String googleRedirect(HubContext ctx) =>
    ctx.config.hasHttpsPublicUrl ? '${ctx.config.publicUrl}/api/oauth/google/callback' : 'http://localhost/dearth-oauth';

/// The same for Spotify (SPEC §13.7).
String spotifyRedirect(HubContext ctx) =>
    ctx.config.hasHttpsPublicUrl ? '${ctx.config.publicUrl}/api/oauth/spotify/callback' : 'http://127.0.0.1:8888/callback';

/// A pasted redirect that carries the provider's refusal instead of a code.
void _pastedError(String? error) {
  if (error == null) return;
  throw HttpError(400, 'sign_in_cancelled',
      error == 'access_denied' ? 'Sign-in was cancelled. Start again and allow access.' : 'Sign-in failed: $error. Start again from Dearth.');
}

Map<String, Object?> _takeState(HubContext ctx, String? state, String provider) {
  ctx.oauthStates.removeWhere((_, v) => DateTime.now().millisecondsSinceEpoch - ((v['createdMs'] as int?) ?? 0) > 15 * 60000);
  final s = state == null ? null : ctx.oauthStates.remove(state);
  if (s == null || s['provider'] != provider) throw HttpError(400, 'bad_state', 'This sign-in link expired. Start again from Dearth.');
  return s;
}

Future<Map<String, Object?>> _finishGoogle(HubContext ctx, String? code, String? state) async {
  if (code == null) throw HttpError(400, 'code_missing', 'That address has no sign-in code. After you allow access, copy the whole address from the browser’s address bar.');
  final s = _takeState(ctx, state, 'google');
  final oauth = await ctx.integrations.googleOAuth();
  if (oauth == null) throw HttpError(424, 'google_client_required');
  final tokens = await oauth.exchangeCode(code, redirectUri: s['redirect']! as String, codeVerifier: s['verifier'] as String?);
  if (tokens.refreshToken == null) throw HttpError(400, 'no_refresh_token', 'Google did not return offline access; remove Dearth from your Google account permissions and try again.');
  final info = await oauth.userInfo(tokens.accessToken);
  final accountId = (info['email'] as String?) ?? (info['sub'] as String? ?? newId());
  await ctx.vault.putJson('${SecretIds.googleAccountPrefix}$accountId', {'email': info['email'], 'tokens': tokens.toJson()});

  // Link calendars: primary on by default, others off until chosen.
  final api = GoogleCalendarApi(ctx.fetcher, () async => tokens.accessToken);
  final calendars = await api.calendarList();
  for (final c in calendars) {
    final id = stableId('gcal', [accountId, c.id]);
    final existing = await ctx.kernel.store.readRow('calendar_sources', id);
    await ctx.kernel.upsert('calendar_sources', id, {
      'kind': 'google',
      'account_id': accountId,
      'remote_id': c.id,
      'name': c.summary,
      'color': _hexColor(c.colorHex),
      'writable': c.writable,
      // Reconnecting (to allow Tasks, say) keeps the family's choices.
      if (existing == null) 'enabled': c.primary,
      if (existing == null) 'is_default': false,
      'deleted': false,
    });
  }
  Map<String, Object?>? family;
  if (s['purpose'] == 'family') {
    try {
      family = await ctx.google.createFamilyCalendar(
        account: accountId,
        share: [for (final e in s['share'] is List ? s['share']! as List : const []) if (e is String) e],
        move: s['move'] == true,
      );
    } on ProviderException catch (e) {
      throw HttpError(502, 'google_failed', 'Signed in, but Google wouldn’t make the Family calendar: ${e.message}');
    }
  }
  ctx.scheduler
    ..runNow('google-calendar')
    ..runNow('google-tasks');
  return {'ok': true, 'email': accountId, 'calendars': calendars.length, 'family': ?family};
}

Future<void> _finishSpotify(HubContext ctx, String? code, String? state) async {
  if (code == null) throw HttpError(400, 'code_missing', 'That address has no sign-in code. After you allow access, copy the whole address from the browser’s address bar.');
  final s = _takeState(ctx, state, 'spotify');
  final clientId = await ctx.integrations.spotifyClientId();
  if (clientId == null) throw HttpError(424, 'spotify_client_required');
  final tokens = await SpotifyAuth(ctx.fetcher, clientId: clientId).exchangeCode(code, redirectUri: s['redirect']! as String, codeVerifier: s['verifier']! as String);
  await ctx.vault.putJson(SecretIds.spotifyAccount, {'tokens': tokens.toJson()});
}

int _hexColor(String? hex) {
  final v = int.tryParse((hex ?? '').replaceFirst('#', ''), radix: 16);
  return v == null ? 0xFF3D9BE9 : 0xFF000000 | v;
}
