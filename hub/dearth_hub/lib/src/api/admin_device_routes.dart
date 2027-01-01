import 'package:dearth_core/dearth_core.dart';
import 'package:shelf/shelf.dart';

import 'admin_router.dart';
import 'context.dart';
import 'http_utils.dart';

/// Pairing approvals, enrollment and the paired devices (FR-ADM-01/02, SPEC §9.2).
void mountAdminDeviceRoutes(AdminRouter admin, HubContext ctx) {
  admin.post('/api/admin/pair/approve', (Request req) async {
    final b = await readJson(req);
    final ok = await ctx.auth.approve(
      b['code'] as String? ?? '',
      role: b['role'] as String?,
      admin: b['admin'] as bool?,
      name: b['name'] as String?,
      orientation: b['orientation'] as String?,
    );
    if (!ok) throw HttpError(404, 'invalid_code', 'No pending pairing with that code');
    return jsonOk({'ok': true});
  });

  admin.post('/api/admin/enroll', (Request req) async {
    final b = await readJson(req);
    // Bringing back a device that was reset: its own name, role and rights.
    final replaces = b['replaces'] as String?;
    final old = replaces == null ? null : await ctx.auth.device(replaces);
    if (replaces != null && (old == null || old.revokedMs != null)) throw HttpError(404, 'unknown_device', 'No device with that id');
    final code = await ctx.auth.enroll(
      name: b['name'] as String? ?? old?.name ?? 'Display',
      role: DeviceRole.all.contains(b['role']) ? b['role']! as String : old?.role ?? DeviceRole.kitchen,
      admin: b['admin'] as bool? ?? old?.admin ?? false,
      orientation: b['orientation'] as String?,
      replaces: replaces,
    );
    return jsonOk({'code': code, 'expiresInS': 1800});
  });

  admin.post('/api/admin/devices/<id>', (Request req, String id) async {
    final b = await readJson(req);
    final before = await ctx.auth.device(id);
    if (before == null || before.revokedMs != null) throw HttpError(404, 'unknown_device', 'No device with that id');
    final updated = await ctx.auth.setDeviceRole(id, role: b['role'] as String?, admin: b['admin'] as bool?);
    if (!updated) throw HttpError(404, 'unknown_device', 'No device with that id');
    final after = await ctx.auth.device(id);
    // Drop the sockets so the device reconnects with its new role/admin and
    // stops receiving tables its old role allowed (SPEC §9.2). setDeviceRole
    // already stored the pending snapshot marker atomically with the auth row;
    // refreshDevice reconnects with a fresh Welcome and preserves that marker.
    if (after != null && (before.role != after.role || before.admin != after.admin)) {
      await ctx.connections.refreshDevice(id);
    }
    return jsonOk({'ok': true});
  });

  // Local owner recovery path: with the admin password (or an admin device),
  // clear every rate-limit bucket so a locked-out household can recover
  // without restarting the Hub. Loopback admin calls are never limited.
  admin.post('/api/admin/rate-limit/reset', (Request req) async {
    ctx.auth.resetRateLimits();
    return jsonOk({'ok': true});
  });

  admin.delete('/api/admin/devices/<id>', (Request req, String id) async {
    final before = await ctx.auth.device(id);
    if (before == null || before.revokedMs != null) throw HttpError(404, 'unknown_device', 'No device with that id');
    await ctx.auth.revoke(id);
    await ctx.connections.disconnect(id);
    return jsonOk({'ok': true});
  });

  admin.post('/api/admin/devices/<id>/command', (Request req, String id) async {
    final b = await readJson(req);
    final result = await ctx.connections.command(id, b['command'] as String? ?? 'ping', args: Map<String, Object?>.from(b['args'] as Map? ?? const {}));
    if (result == null) throw HttpError(504, 'device_unreachable', 'The device is offline or did not answer');
    return jsonOk({'ok': result.ok, 'data': result.data});
  });
}
