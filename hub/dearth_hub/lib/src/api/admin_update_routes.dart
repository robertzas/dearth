import 'package:shelf/shelf.dart';

import 'admin_router.dart';
import 'context.dart';
import 'http_utils.dart';

/// Hub updates (FR-ADM-04, SPEC §15.3).
void mountAdminUpdateRoutes(AdminRouter admin, HubContext ctx) {
  admin.get('/api/admin/update', (Request req) async {
    return jsonOk(await ctx.updates.status());
  });

  admin.post('/api/admin/update/check', (Request req) async {
    if (!ctx.config.fakeProviders) await ctx.updates.check();
    return jsonOk(await ctx.updates.status());
  });

  admin.post('/api/admin/update/install', (Request req) async {
    try {
      await ctx.updates.install();
    } on StateError catch (e) {
      throw HttpError(409, 'cannot_update', e.message);
    }
    return jsonOk(await ctx.updates.status());
  });
}
