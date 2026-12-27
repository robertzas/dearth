import 'dart:async';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

import '../integrations.dart';
import '../jobs/photos_job.dart' hide cancelPickerPolls;
import 'admin_router.dart';
import 'context.dart';
import 'http_utils.dart';

final _log = Logger('photos');

/// Stops every picker poll (Hub shutdown / tests), as this module exposed
/// before the poll registry moved beside the photos job.
void cancelPickerPolls() => cancelAllPickerPolls();

/// Photo sources and the Google Photos picker (SPEC §13.5).
void mountAdminPhotoRoutes(AdminRouter admin, HubContext ctx) {
  admin.post('/api/admin/photos/sources', (Request req) async {
    final b = await readJson(req);
    final kind = b['kind'] as String? ?? '';
    final cfg = Map<String, Object?>.from(b['config'] as Map? ?? const {});
    switch (kind) {
      case 'amazon':
        if (AmazonShareLink.parse(cfg['shareUrl'] as String? ?? '') == null) throw HttpError(400, 'bad_link', 'Paste an Amazon Photos share link');
      case 'folder':
        if ((cfg['path'] as String? ?? '').isEmpty) throw HttpError(400, 'path_required');
      case 'immich':
        if ((cfg['url'] as String? ?? '').isEmpty || (b['apiKey'] as String? ?? '').isEmpty) throw HttpError(400, 'immich_required', 'URL and API key are required');
      case 'google':
        if ((await ctx.integrations.googleAccounts()).isEmpty) throw HttpError(424, 'google_required', 'Connect a Google account first');
      default:
        throw HttpError(400, 'unknown_kind');
    }
    final key = photoSourceKey(kind, cfg);
    if (key != null) {
      final db = ctx.kernel.db;
      final others = await (db.select(db.photoSources)..where((t) => t.kind.equals(kind) & t.deleted.equals(false))).get();
      if (others.any((o) => photoSourceKey(o.kind, decodeJsonMap(o.config)) == key)) throw HttpError(409, 'duplicate_source', 'That album is already one of your photo sources');
    }
    final id = await ctx.kernel.create('photo_sources', {'kind': kind, 'name': b['name'] ?? _defaultName(kind), 'config': cfg, 'enabled': true});
    if (kind == 'immich') await ctx.vault.putJson('${SecretIds.immichPrefix}$id', {'apiKey': b['apiKey']});
    if (kind == 'google') return jsonOk({'id': id, ...await _newPickerSession(ctx, id)});
    ctx.scheduler.runNow('photos');
    return jsonOk({'id': id});
  });

  admin.delete('/api/admin/photos/sources/<id>', (Request req, String id) async {
    await removePhotoSource(ctx.kernel, id);
    await ctx.vault.remove('${SecretIds.immichPrefix}$id');
    return jsonOk({'ok': true});
  });

  admin.post('/api/admin/photos/sources/<id>/pick', (Request req, String id) async {
    return jsonOk(await _newPickerSession(ctx, id));
  });

  admin.post('/api/admin/photos/refresh', (Request req) async {
    ctx.scheduler.runNow('photos');
    return jsonOk({'ok': true});
  });
}

String _defaultName(String kind) => switch (kind) {
      'amazon' => 'Amazon Photos',
      'google' => 'Google Photos',
      'immich' => 'Immich',
      'folder' => 'Photo folder',
      _ => 'Photos',
    };

Future<Map<String, Object?>> _newPickerSession(HubContext ctx, String sourceId) async {
  final account = (await ctx.integrations.googleAccounts()).firstOrNull;
  if (account == null) throw HttpError(424, 'google_required');
  final picker = GooglePhotosPicker(ctx.fetcher, () => ctx.integrations.googleAccessToken(account));
  final session = await picker.createSession();
  // Remember the account with the session so polling later cannot drift to
  // another account if accounts are reordered or removed (HUB-17).
  await changePickerSessions(ctx.jobs, sourceId, add: session.id, account: account);
  // Poll for the picked items while the family picks on a phone. A newer
  // session for the source replaces this one, and deleting the source or
  // stopping the Hub cancels the timer at once (HUB-17).
  final poll = startPickerPoll(sourceId);
  unawaited(_pollPickerSession(ctx, sourceId, account, session, poll));
  return {'pickerUri': '${session.pickerUri}', 'sessionId': session.id};
}

/// Polls [session] until the family has picked or the poll is cancelled.
/// Everything is caught here because it is launched unawaited; failures are
/// logged and reported through the job state instead of becoming unhandled.
Future<void> _pollPickerSession(HubContext ctx, String sourceId, String account, PickerSession session, PickerPoll poll) async {
  final picker = GooglePhotosPicker(ctx.fetcher, () => ctx.integrations.googleAccessToken(account));
  var errors = 0;
  try {
    for (var i = 0; i < 120; i++) {
      if (!await poll.wait(session.pollInterval) || poll.cancelled) return;
      final PickerSession s;
      try {
        s = await picker.getSession(session.id);
        errors = 0;
      } on ProviderException catch (e) {
        errors++;
        // Revoked sign-in or an expired session will never answer; stop
        // instead of polling 120 times into the void (HUB-17).
        if (e.isAuth || e.status == 404 || e.status == 410 || errors >= 3) break;
        continue;
      } on Object catch (e) {
        _log.warning('Google Photos picker poll for $sourceId failed: $e');
        if (++errors >= 3) break;
        continue;
      }
      if (poll.cancelled) return;
      if (s.itemsSet) {
        try {
          await ctx.scheduler.runAndWait('photos');
        } on Object catch (e, st) {
          _log.warning('Google Photos import after picker $sourceId failed: $e', e, st);
          try {
            await ctx.kernel.upsertChanged('photo_sources', sourceId, {'status': 'error · import after pick failed: $e'});
          } on Object catch (_) {}
        }
        return;
      }
    }
  } on Object catch (e, st) {
    _log.warning('Google Photos picker poll for $sourceId failed: $e', e, st);
  } finally {
    finishPickerPoll(poll);
  }
}
