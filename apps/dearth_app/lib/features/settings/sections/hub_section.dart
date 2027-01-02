import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart' show DearthDb, DeviceRole, ProfileRole;
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/grown_up.dart';
import '../../../app/shell.dart' show syncLabel;
import '../../../core/data/household.dart';
import '../../../core/format.dart';
import '../../../core/providers.dart';
import '../../../core/solo/built_in_hub.dart';
import '../../../core/solo/solo_backup.dart';
import '../../../core/sync/hub_api.dart';
import '../settings_screen.dart';
import 'hub_move.dart';

enum _SoloTask { backup, restore }

/// Persisted flag read by [GrownUpController] at startup (grown_up.dart):
/// after a restore strips PIN hashes, the gate stays locked until a fresh
/// adult PIN is set.
const _pinResetKey = 'grownup.pinResetRequired';

String _describeFailure(Object e) => switch (e) {
  FormatException(:final message) => message,
  HubApiException(:final friendly) => friendly,
  _ => '$e',
};

String _roleLabel(String role) => switch (role) {
  DeviceRole.kitchen => 'Kitchen',
  DeviceRole.personal => 'Personal',
  DeviceRole.entry => 'Entry',
  DeviceRole.kidRoom => 'Kid room',
  DeviceRole.custom => 'Custom',
  _ => role,
};

/// What happened when restoring a Solo backup (OPS-9). [error] is already a
/// user-facing message; [ok] is true when the Hub import committed and the
/// local replica caught up (or was marked pending a retry).
class SoloRestoreOutcome {
  const SoloRestoreOutcome.ok(this.ops, this.blobs) : error = null;
  const SoloRestoreOutcome.failed(this.error) : ops = 0, blobs = 0;
  final int ops;
  final int blobs;
  final String? error;
  bool get ok => error == null;
}

/// Lets the adult pick a backup file from the backups folder. Returns null
/// when cancelled or when there are no backups.
Future<File?> pickSoloBackup(BuildContext context, WidgetRef ref) async {
  final backups = await listSoloBackups();
  if (!context.mounted) return null;
  if (backups.isEmpty) {
    ref.read(toastProvider).show('No backups found in Documents/Dearth Backups', emoji: '🔎');
    return null;
  }
  return showDSheet<File>(
    context,
    title: 'Restore from a backup',
    id: 'hub.solo.restore.sheet',
    builder: (sheet) {
      final t = DTheme.of(sheet);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Backups in Documents/Dearth Backups:', style: t.text.caption),
          SizedBox(height: t.space.xs),
          for (final f in backups)
            DListRow(
              id: 'hub.solo.restore.${f.uri.pathSegments.last}',
              title: f.uri.pathSegments.last.replaceAll('dearth-solo-backup-', '').replaceAll('.jsonl', ''),
              subtitle: '${(f.lengthSync() / (1 << 20)).toStringAsFixed(1)} MB',
              leading: const DEmoji('💾', size: 30),
              chevron: true,
              onTap: () => Navigator.of(sheet).pop(f),
            ),
        ],
      );
    },
  );
}

/// Confirms replacing this Solo setup's household with the picked backup.
Future<bool> confirmSoloRestore(BuildContext context) async {
  final ok = await confirmDialog(
    context,
    title: 'Restore this backup?',
    message:
        'The backup’s family data and pictures are merged into this household. Anything already changed here after the backup was taken keeps its latest change; pictures are kept only if they are in the backup or already here. This fresh Solo setup’s placeholder is replaced. Grown-up PINs are not in backups, so set them again afterwards.',
    confirmLabel: 'Restore',
  );
  return ok;
}

Future<bool> _hasAuthoritativeAdultPin(DearthDb db) async {
  final rows = await (db.select(db.profiles)
        ..where((p) => p.deleted.equals(false))
        ..where((p) => p.archived.equals(false)))
      .get();
  return rows.any((p) => (p.role == ProfileRole.adult || p.role == ProfileRole.caregiver) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
}

/// Reconciles an ambiguous restore failure with the authoritative Hub before
/// choosing the PIN-reset state (OPS-9/SEC-1): the import may have committed a
/// PIN-less household or never committed at all. Sync unavailable stays
/// fail-closed/locked with retry instead of trusting a stale local PIN.
Future<void> _reconcileAmbiguousRestore(WidgetRef ref) async {
  final grownUp = ref.read(grownUpProvider.notifier);
  grownUp.beginRestore();
  var synced = false;
  var hasPin = false;
  try {
    final client = ref.read(syncClientProvider);
    if (client != null) {
      synced = await client.refreshFromHub(timeout: const Duration(seconds: 10));
      if (synced) hasPin = await _hasAuthoritativeAdultPin(ref.read(dbProvider));
    }
  } on Object {
    synced = false;
  }
  if (!synced) {
    await grownUp.requirePinReset(restoreConfirmed: true, syncPending: true);
  } else if (hasPin) {
    // The Hub did not replace this household with a PIN-less restore: keep
    // the reset gate but offer the existing-PIN path, never force a new PIN.
    await grownUp.requirePinReset();
  } else {
    await grownUp.requirePinReset(restoreConfirmed: true);
  }
}

/// Imports [file] into the built-in Hub, waits for the local replica to catch
/// up, then locks grown-up mode behind a fresh PIN (OPS-9/SEC-1). The reset
/// flag is persisted only after local scan and blob preflight, immediately
/// before the Hub import. When [alreadyReset] is true (a recovery-scoped
/// restore from the PIN-reset panel), a pre-import failure never clears the
/// existing reset gate.
Future<SoloRestoreOutcome> restoreSoloBackupFile(BuildContext context, WidgetRef ref, HubApi api, File file, {bool alreadyReset = false}) async {
  final grownUp = ref.read(grownUpProvider.notifier);
  final db = ref.read(dbProvider);
  var pinResetArmed = false;
  var importStarted = false;
  try {
    final result = await importSoloBackup(
      api,
      file,
      onBeforeImport: () async {
        try {
          await db.kvSet(_pinResetKey, '1');
        } on Object {
          throw StateError('Could not save the PIN reset requirement');
        }
        // Latch the gate closed before the Hub import can emit ops over the
        // live sync socket: the restored snapshot may clear every PIN hash
        // while the HTTP import response is still pending (OPS-9/SEC-1).
        grownUp.beginRestore();
        pinResetArmed = true;
        importStarted = true;
      },
    );
    // The Hub commit is done; the local replica catches up asynchronously.
    // Latch the gate closed before the snapshot can replace the profiles so a
    // restored PIN-less household never opens in between (SEC-1/OPS-9).
    grownUp.beginRestore();
    var synced = false;
    var hasAuthoritativePin = false;
    try {
      final client = ref.read(syncClientProvider);
      if (client != null) {
        synced = await client.refreshFromHub(timeout: const Duration(seconds: 10));
        if (synced) hasAuthoritativePin = await _hasAuthoritativeAdultPin(db);
      }
    } on Object {
      synced = false;
    }
    if (!synced) {
      // Could not verify the restored household against the Hub: stay locked
      // and reset-required, with retry/restore recovery, no stale shortcut.
      await grownUp.requirePinReset(restoreConfirmed: true, syncPending: true);
    } else {
      await grownUp.requirePinReset(restoreConfirmed: !hasAuthoritativePin);
    }
    if (context.mounted) {
      ref.read(toastProvider).show('Restored ${result.ops} changes and ${result.blobs} pictures. Set a fresh grown-up PIN.', emoji: '✅');
      ref.read(syncClientProvider)?.nudge();
    }
    return SoloRestoreOutcome.ok(result.ops, result.blobs);
  } on Object catch (e) {
    // Only roll back when the failure provably happened before the Hub
    // could commit the import: local scan/preflight errors or a definite 4xx
    // rejection. A network error, timeout or 5xx after sending the import
    // is ambiguous (the Hub may have committed), so reconcile with the Hub
    // before choosing the reset state.
    final notCommitted = !importStarted || (e is HubApiException && e.status >= 400 && e.status < 500);
    final message = 'Restore failed: ${_describeFailure(e)}';
    if (context.mounted) {
      ref.read(toastProvider).show(message, emoji: '⚠️', tone: DBannerTone.warning);
    }
    if (alreadyReset) {
      if (!notCommitted) {
        await _reconcileAmbiguousRestore(ref);
      } else {
        grownUp.endRestore();
      }
    } else if (pinResetArmed && notCommitted) {
      try {
        await grownUp.clearPinResetRequired();
      } on Object {
        // Keep the original restore error; leaving the flag set is fail-closed.
      }
    } else if (pinResetArmed && !notCommitted) {
      await _reconcileAmbiguousRestore(ref);
    }
    return SoloRestoreOutcome.failed(message);
  }
}

/// Hub connection, pairing approvals and devices (SPEC §9.2, FR-ADM-01).
class HubSection extends ConsumerStatefulWidget {
  const HubSection({super.key});

  @override
  ConsumerState<HubSection> createState() => _HubSectionState();
}

class _HubSectionState extends ConsumerState<HubSection> {
  Map<String, Object?>? _status;
  String? _error;
  _SoloTask? _soloTask;
  String? _soloError;
  bool _restoreActive = false;
  bool _leaving = false;
  String? _leaveError;
  Timer? _poll;

  bool get _soloBusy => _soloTask != null || _restoreActive;

  String get _soloProgressLabel => switch (_soloTask) {
    _SoloTask.backup => 'Backing up the family’s data and pictures…',
    _SoloTask.restore => 'Checking and restoring the backup…',
    null => '',
  };

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final api = ref.read(hubApiProvider);
    if (api == null || !ref.read(sessionProvider).admin) return;
    try {
      final s = await api.get('/api/admin/status');
      if (mounted) {
        setState(() {
          _status = s;
          _error = null;
        });
      }
    } on HubApiException catch (e) {
      if (mounted) setState(() => _error = e.friendly);
    }
  }

  Future<void> _approve(HubApi api, String code) async {
    try {
      await api.post('/api/admin/pair/approve', {'code': code});
      ref.read(toastProvider).show('Approved', emoji: '✅');
      await _load();
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️');
    }
  }

  Future<void> _enroll(HubApi api) async {
    try {
      final r = await api.post('/api/admin/enroll', {'name': 'New display', 'role': 'kitchen'});
      if (!mounted) return;
      await showDSheet<void>(
        context,
        title: 'Enrollment code',
        builder: (sheet) {
          final t = DTheme.of(sheet);
          return Column(
            children: [
              Text('Enter this code on the new display (valid for 30 minutes):', style: t.text.body),
              SizedBox(height: t.space.lg),
              tid('hub.enroll.code', Text('${r['code']}', style: t.text.display.copyWith(letterSpacing: 6 * t.scale))),
              SizedBox(height: t.space.lg),
            ],
          );
        },
      );
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️');
    }
  }

  /// Changes another display's role or admin rights through the Hub's admin
  /// API (FR-ADM-01): `devices.role` is Hub-owned (SEC-15), so a local settings
  /// write is refused by the role-scoped Mutator. The Hub drops its socket and
  /// forces a role-filtered snapshot so the display reconnects under the new
  /// identity.
  Future<void> _editDevice(HubApi api, Map<String, Object?> device) async {
    if (!await ensureGrownUp(context, ref, reason: 'Changing a display’s access needs a grown-up')) return;
    if (!mounted) return;
    final id = '${device['id']}';
    final name = '${device['name']}';
    final role = '${device['role']}';
    final db = ref.read(dbProvider);
    final kidRows = await (db.select(db.profiles)..where((p) => p.role.equals(ProfileRole.child))).get();
    final kids = [
      for (final p in kidRows)
        if (!p.deleted && !p.archived) (id: p.id, name: p.name),
    ];
    if (!mounted) return;
    final result = await showDSheet<({String? role, bool admin, String? ownerProfileId, bool setOwner})>(
      context,
      title: 'Access for $name',
      id: 'hub.device.$id.sheet',
      builder: (_) => _DeviceAccessSheet(
        id: id,
        initialRole: DeviceRole.isAssignable(role) ? role : null,
        initialAdmin: device['admin'] == true,
        initialOwnerProfileId: device['owner_profile_id'] as String?,
        kids: kids,
      ),
    );
    if (result == null || !mounted) return;
    try {
      await api.post('/api/admin/devices/$id', {
        'admin': result.admin,
        if (result.role != null) 'role': result.role,
        if (result.setOwner) 'owner_profile_id': result.ownerProfileId,
      });
      if (!mounted) return;
      final message = result.role == null ? '$name updated' : '$name is now ${_roleLabel(result.role!)}${result.admin ? ' · admin' : ''}';
      ref.read(toastProvider).show(message, emoji: '✅');
      await _load();
    } on HubApiException catch (e) {
      if (!mounted) return;
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️');
    }
  }

  /// Removes another device from the Hub (FR-ADM-01): its token stops
  /// working at once, so it has to pair again to come back.
  Future<void> _remove(HubApi api, Map<String, Object?> device) async {
    if (!await ensureGrownUp(context, ref, reason: 'Removing a device needs a grown-up')) return;
    if (!mounted) return;
    final name = '${device['name']}';
    final ok = await confirmDialog(
      context,
      title: 'Remove $name?',
      message: 'It stops syncing at once and leaves this list. To bring it back, pair it again with a new code.',
      confirmLabel: 'Remove',
      danger: true,
    );
    if (!ok) return;
    try {
      await api.delete('/api/admin/devices/${device['id']}');
      ref.read(toastProvider).show('$name removed', emoji: '🗑️');
      await _load();
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️');
    }
  }

  Future<void> _backUpNow(HubApi api) async {
    try {
      await api.post('/api/admin/backup', const {});
      ref.read(toastProvider).show('Backed up', emoji: '💾');
      await _load();
    } on HubApiException catch (e) {
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️');
    }
  }

  Future<void> _backupSolo(HubApi api) async {
    if (_soloTask != null) return;
    setState(() {
      _soloTask = _SoloTask.backup;
      _soloError = null;
    });
    try {
      final file = await exportSoloBackup(api);
      if (!mounted) return;
      await showDSheet<void>(
        context,
        title: 'Backup saved',
        id: 'hub.solo.backup.done',
        builder: (sheet) {
          final t = DTheme.of(sheet);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Keep this file somewhere safe. It is plain text (family data and pictures, but no grown-up PINs), so anyone with the file can read it. To restore it later, set up a Solo device again and open Settings → Hub → Restore from a backup. You will set fresh PINs after restoring.',
                style: t.text.body,
              ),
              SizedBox(height: t.space.md),
              tid('hub.solo.backup.path', SelectableText(file.path, style: t.text.caption)),
              SizedBox(height: t.space.lg),
              DButton(label: 'Done', id: 'hub.solo.backup.ok', expand: true, onPressed: () => Navigator.of(sheet).pop()),
            ],
          );
        },
      );
    } on Object catch (e) {
      if (!mounted) return;
      final message = 'Backup failed: ${_describeFailure(e)}';
      setState(() => _soloError = message);
      ref.read(toastProvider).show(message, emoji: '⚠️', tone: DBannerTone.warning);
    } finally {
      if (mounted) setState(() => _soloTask = null);
    }
  }

  Future<void> _restoreSolo(HubApi api) async {
    if (_soloBusy || _leaving) return;
    setState(() => _restoreActive = true);
    try {
      if (!await ensureGrownUp(context, ref, reason: 'Restoring a backup needs a grown-up')) return;
      if (!mounted) return;
      final picked = await pickSoloBackup(context, ref);
      if (picked == null || !mounted) return;
      final ok = await confirmSoloRestore(context);
      if (!ok || !mounted) return;
      setState(() {
        _soloTask = _SoloTask.restore;
        _soloError = null;
      });
      final outcome = await restoreSoloBackupFile(context, ref, api, picked);
      if (!mounted) return;
      if (outcome.error != null) setState(() => _soloError = outcome.error);
      await _load();
    } on Object catch (e) {
      if (!mounted) return;
      final message = 'Restore failed: ${_describeFailure(e)}';
      setState(() => _soloError = message);
      ref.read(toastProvider).show(message, emoji: '⚠️', tone: DBannerTone.warning);
    } finally {
      if (mounted) {
        setState(() {
          _restoreActive = false;
          if (_soloTask == _SoloTask.restore) _soloTask = null;
        });
      } else {
        _restoreActive = false;
      }
    }
  }

  Future<void> _editOwnRole(HubApi api, {required String id, required String name, required String role}) async {
    if (!await ensureGrownUp(context, ref, reason: 'Changing this display’s role needs a grown-up')) return;
    if (!mounted) return;
    final result = await showDSheet<({String? role, bool admin, String? ownerProfileId, bool setOwner})>(
      context,
      title: 'Access for $name',
      id: 'hub.device.$id.sheet',
      builder: (_) => _DeviceAccessSheet(
        id: id,
        initialRole: DeviceRole.isAssignable(role) ? role : null,
        initialAdmin: true,
        allowAdmin: false,
        allowKidRoom: false,
      ),
    );
    if (result == null || result.role == null || !mounted) return;
    try {
      await api.post('/api/admin/devices/$id', {
        'role': result.role,
        if (result.setOwner) 'owner_profile_id': result.ownerProfileId,
      });
      if (!mounted) return;
      ref.read(toastProvider).show('$name is now ${_roleLabel(result.role!)}', emoji: '✅');
      await _load();
    } on HubApiException catch (e) {
      if (!mounted) return;
      ref.read(toastProvider).show(e.friendly, emoji: '⚠️');
    }
  }

  Future<void> _leave() async {
    if (_soloBusy || _leaving) return;
    if (!await ensureGrownUp(context, ref, reason: 'Disconnecting needs a grown-up')) return;
    if (!mounted) return;
    final session = ref.read(sessionProvider);
    final demo = session.isDemo;
    final (title, message, label) = session.isToybox
        ? ('Leave Toybox mode?', 'The Toybox’s levels and played games are removed from this device. You can then connect a Hub or start again.', 'Leave Toybox mode')
        : session.isSolo
            ? (
                'Delete this household?',
                'This device holds the family’s only copy: people, calendars, lists, chores, stars and photos are deleted for good. Back up to a file first to keep a copy, or move to a Hub instead.',
                'Delete everything',
              )
            : demo
            ? ('Leave the demo?', 'The demo family is removed from this device.', 'Leave demo')
            : ('Disconnect this display?', 'This device forgets the Hub and its local copy. The family’s data stays on the Hub.', 'Disconnect');
    final ok = await confirmDialog(context, title: title, message: message, confirmLabel: label, danger: !demo);
    if (!ok || !mounted) return;
    setState(() {
      _leaving = true;
      _leaveError = null;
    });
    try {
      await ref.read(sessionProvider.notifier).reset();
    } on Object catch (e) {
      if (!mounted) return;
      final text = session.isSolo
          ? 'Couldn’t delete this household: ${_describeFailure(e)}'
          : session.isToybox
              ? 'Couldn’t leave Toybox mode: ${_describeFailure(e)}'
              : session.isDemo
                  ? 'Couldn’t leave the demo: ${_describeFailure(e)}'
                  : 'Couldn’t disconnect: ${_describeFailure(e)}';
      setState(() => _leaveError = text);
      ref.read(toastProvider).show(text, emoji: '⚠️', tone: DBannerTone.warning);
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  Future<void> _switch(Future<void> Function(BuildContext) sheet) async {
    if (_soloBusy || _leaving) return;
    if (!await ensureGrownUp(context, ref, reason: 'Moving the household needs a grown-up')) return;
    if (mounted) await sheet(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final session = ref.watch(sessionProvider);
    final sync = ref.watch(syncStateProvider).value;
    final pending = ref.watch(outboxCountProvider).value ?? 0;
    final api = ref.watch(hubApiProvider);
    final hub = _status?['hub'] as Map<String, Object?>?;
    final devices = [for (final d in (_status?['devices'] as List? ?? const [])) if (d is Map<String, Object?>) d];
    final pairings = [for (final p in (_status?['pendingPairings'] as List? ?? const [])) if (p is Map<String, Object?>) p];
    final backups = _status?['backups'] as Map<String, Object?>?;
    final selfDevice = devices.where((d) => d['id'] == session.effectiveDeviceId).firstOrNull;
    final selfRole = selfDevice?['role'] is String ? selfDevice!['role']! as String : session.role;
    final soloBusy = _soloBusy || _leaving;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Connection',
          children: [
            if (session.isDemo)
              const DListRow(title: 'Demo mode', subtitle: 'A sample family that lives only on this device', leading: DEmoji('🧪', size: 30))
            else if (session.isToybox)
              const DListRow(id: 'hub.toybox', title: 'Toybox only', subtitle: 'Just the games, for one child, on this device. Nothing leaves it.', leading: DEmoji('🧸', size: 30))
            else if (session.isSolo) ...[
              DListRow(
                id: 'hub.solo',
                title: 'On its own',
                subtitle: 'Its own Hub, inside the app: the family’s data lives on this device${sync == null || sync.isHealthy ? '' : ' · ${syncLabel(sync, t.colors).$1}'}',
                leading: const DEmoji('📟', size: 30),
              ),
              if (hub != null) DListRow(title: 'Built-in Hub', subtitle: '${hub['version']} · ${hub['seq']} changes · ${_size(hub['dbBytes'])}'),
              DListRow(
                id: 'hub.device.${session.effectiveDeviceId}',
                title: 'This display',
                subtitle: '${_roleLabel(selfRole)}${session.admin ? ' · admin' : ''} · change what this screen shows',
                leading: Icon(Icons.tablet_rounded, color: t.colors.accent),
                trailing: DButton(
                  label: 'Role',
                  size: DButtonSize.sm,
                  tone: DButtonTone.ghost,
                  id: 'hub.device.${session.effectiveDeviceId}.role',
                  onPressed: api == null || soloBusy
                      ? null
                      : () => _editOwnRole(api, id: session.effectiveDeviceId, name: session.deviceName ?? 'This display', role: selfRole),
                ),
              ),
              if (_soloTask != null)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      tid('hub.solo.progress', Text(_soloProgressLabel, style: t.text.bodyStrong)),
                      SizedBox(height: t.space.xs),
                      RepaintBoundary(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4 * t.scale),
                          child: LinearProgressIndicator(minHeight: 4 * t.scale, color: t.colors.accent, backgroundColor: t.colors.surfaceSunken),
                        ),
                      ),
                    ],
                  ),
                ),
              DListRow(
                id: 'hub.move',
                title: 'Move to a Hub',
                subtitle: 'Set up a Hub at home, then bring everything here over to it',
                leading: Icon(Icons.drive_file_move_rounded, color: t.colors.accent),
                onTap: soloBusy ? null : () => _switch(showMoveToHubSheet),
              ),
              if (api != null) ...[
                DListRow(
                  id: 'hub.solo.backup',
                  title: 'Back up to a file',
                  subtitle: _soloTask == _SoloTask.backup ? _soloProgressLabel : 'Save the family’s data and pictures to Documents/Dearth Backups',
                  leading: Icon(Icons.save_alt_rounded, color: t.colors.accent),
                  trailing: _soloTask == _SoloTask.backup
                      ? SizedBox.square(dimension: 20 * t.scale, child: CircularProgressIndicator(strokeWidth: 2.5 * t.scale, color: t.colors.accent))
                      : null,
                  onTap: soloBusy ? null : () => _backupSolo(api),
                ),
                DListRow(
                  id: 'hub.solo.restore',
                  title: 'Restore from a backup',
                  subtitle: _soloTask == _SoloTask.restore ? _soloProgressLabel : 'Bring back a backup made on this or another Solo device',
                  leading: Icon(Icons.settings_backup_restore_rounded, color: t.colors.accent),
                  trailing: _soloTask == _SoloTask.restore
                      ? SizedBox.square(dimension: 20 * t.scale, child: CircularProgressIndicator(strokeWidth: 2.5 * t.scale, color: t.colors.accent))
                      : null,
                  onTap: soloBusy ? null : () => _restoreSolo(api),
                ),
              ],
            ] else ...[
              DListRow(
                id: 'hub.status',
                title: session.hubUrl ?? 'Hub',
                subtitle: sync == null ? '' : '${syncLabel(sync, t.colors).$1}${pending > 0 ? ' · $pending changes waiting' : ''}${sync.error == null ? '' : ' · ${sync.error}'}',
                leading: Icon(Icons.hub_rounded, color: sync?.isHealthy ?? false ? t.colors.success : t.colors.warning),
              ),
              DListRow(title: 'This device', subtitle: '${session.deviceName ?? 'Display'} · ${session.role}${session.admin ? ' · admin' : ''}'),
              if (hub != null) DListRow(title: 'Hub version', subtitle: '${hub['version']} · ${hub['seq']} changes · ${hub['fakeProviders'] == true ? 'demo providers' : 'live providers'}'),
              if (BuiltInHub.supported)
                DListRow(
                  id: 'hub.solo.start',
                  title: 'Run this device on its own',
                  subtitle: 'Take a copy of the family’s data and stop syncing with this Hub',
                  leading: Icon(Icons.offline_bolt_rounded, color: t.colors.accent),
                  onTap: () => _switch(showRunOnItsOwnSheet),
                ),
            ],
            if (_leaving)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tid(
                      'hub.leave.progress',
                      Text(
                        session.isSolo
                            ? 'Deleting this household…'
                            : session.isToybox
                                ? 'Leaving Toybox mode…'
                                : session.isDemo
                                    ? 'Leaving the demo…'
                                    : 'Disconnecting…',
                        style: t.text.bodyStrong,
                      ),
                    ),
                    SizedBox(height: t.space.xs),
                    RepaintBoundary(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4 * t.scale),
                        child: LinearProgressIndicator(minHeight: 4 * t.scale, color: t.colors.accent, backgroundColor: t.colors.surfaceSunken),
                      ),
                    ),
                  ],
                ),
              ),
            DListRow(
              id: 'hub.leave',
              title: session.isToybox
                  ? 'Leave Toybox mode'
                  : session.isDemo
                      ? 'Leave demo and connect a Hub'
                      : session.isSolo
                          ? 'Delete this household'
                          : 'Disconnect this display',
              leading: Icon(Icons.logout_rounded, color: t.colors.danger),
              onTap: soloBusy || _leaving ? null : _leave,
            ),
            if (_soloError != null)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.xs),
                child: DBanner(title: _soloError!, tone: DBannerTone.warning, id: 'hub.solo.error'),
              ),
            if (_leaveError != null)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.xs),
                child: DBanner(title: _leaveError!, tone: DBannerTone.warning, id: 'hub.leave.error'),
              ),
          ],
        ),
        // Nothing else can join the built-in Hub: it listens on this device only.
        if (api != null && session.admin && !session.isSolo) ...[
          if (pairings.isNotEmpty)
            SettingsGroup(
              title: 'Waiting to join',
              children: [
                for (final p in pairings)
                  DListRow(
                    id: 'hub.pairing.${p['code']}',
                    title: '${p['name']}',
                    subtitle: 'Code ${p['code']} · ${p['platform'] ?? 'device'}',
                    leading: const DEmoji('📲', size: 30),
                    trailing: DButton(label: 'Approve', size: DButtonSize.sm, id: 'hub.approve.${p['code']}', onPressed: () => _approve(api, '${p['code']}')),
                  ),
              ],
            ),
          if (backups != null) _BackupsGroup(status: backups, onBackUpNow: () => _backUpNow(api)),
          SettingsGroup(
            title: 'Devices',
            footer: _error,
            children: [
              for (final d in devices)
                DListRow(
                  id: 'hub.device.${d['id']}',
                  title: d['id'] == session.deviceId ? '${d['name']} (this display)' : '${d['name']}',
                  subtitle: [
                    '${d['role']}${d['admin'] == true ? ' · admin' : ''} · ${d['online'] == true ? 'online' : 'offline'}',
                    if (d['online'] == true) ...deviceHealth(d['telemetry']),
                  ].join(' · '),
                  leading: Icon(Icons.circle, size: 14 * t.scale, color: d['online'] == true ? t.colors.success : t.colors.inkTertiary),
                  // This display leaves with "Disconnect this display" above.
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DButton(
                        label: 'Role',
                        size: DButtonSize.sm,
                        tone: DButtonTone.ghost,
                        id: 'hub.device.${d['id']}.role',
                        onPressed: d['id'] == session.deviceId
                            ? () => _editOwnRole(api, id: '${d['id']}', name: '${d['name']}', role: '${d['role']}')
                            : () => _editDevice(api, d),
                      ),
                      if (d['id'] != session.deviceId) ...[
                        SizedBox(width: t.space.xxs),
                        DButton(
                          label: 'Remove',
                          size: DButtonSize.sm,
                          tone: DButtonTone.ghost,
                          id: 'hub.device.${d['id']}.remove',
                          onPressed: () => _remove(api, d),
                        ),
                      ],
                    ],
                  ),
                ),
              DListRow(
                id: 'hub.enroll',
                title: 'Add a display with a code',
                subtitle: 'Creates a one-time enrollment code',
                leading: Icon(Icons.add_to_queue_rounded, color: t.colors.accent),
                onTap: () => _enroll(api),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Admin controls for another display's role and admin rights (FR-ADM-01):
/// returns the selected role/admin for [HubSection] to send to the Hub's
/// admin device route.
class _DeviceAccessSheet extends StatefulWidget {
  const _DeviceAccessSheet({
    required this.id,
    required this.initialRole,
    required this.initialAdmin,
    this.allowAdmin = true,
    this.allowKidRoom = true,
    this.initialOwnerProfileId,
    this.kids = const [],
  });

  final String id;
  final String? initialRole;
  final bool initialAdmin;
  final bool allowAdmin;

  /// Kid room is a one-way restriction for the sole admin display; self-edit
  /// keeps it out so an admin cannot lock itself out of Hub management (SEC-15).
  final bool allowKidRoom;
  final String? initialOwnerProfileId;
  final List<({String id, String name})> kids;

  @override
  State<_DeviceAccessSheet> createState() => _DeviceAccessSheetState();
}

class _DeviceAccessSheetState extends State<_DeviceAccessSheet> {
  String? _role;
  late bool _admin;
  String? _owner;

  @override
  void initState() {
    super.initState();
    _role = widget.allowKidRoom || widget.initialRole != DeviceRole.kidRoom ? widget.initialRole : null;
    _admin = widget.initialAdmin;
    _owner = widget.initialOwnerProfileId;
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final changedAdmin = widget.allowAdmin && _admin != widget.initialAdmin;
    final changedOwner = _owner != widget.initialOwnerProfileId;
    final kidRoom = _role == DeviceRole.kidRoom;
    final needsOwner = kidRoom && widget.kids.isNotEmpty && _owner == null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Choose what this display can see and change. Changing its role makes it refresh its data from the Hub.',
          style: t.text.body.copyWith(color: t.colors.inkSecondary),
        ),
        SizedBox(height: t.space.md),
        Text('Role', style: t.text.body.copyWith(fontWeight: FontWeight.w600)),
        // Entry has no dedicated layout yet (FR-DEV-02); existing entry
        // devices keep their label/ACL, but the sheet must not assign it
        // (UX-16/L3).
        for (final (value, label) in const [
          (DeviceRole.kitchen, 'Kitchen'),
          (DeviceRole.personal, 'Personal'),
          (DeviceRole.kidRoom, 'Kid room'),
        ])
          if (value != DeviceRole.kidRoom || widget.allowKidRoom)
            DListRow(
            id: 'hub.device.${widget.id}.role.$value',
            title: label,
            toggled: _role == value,
            leading: Icon(
              _role == value ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              color: _role == value ? t.colors.accent : t.colors.inkTertiary,
            ),
            onTap: () => setState(() => _role = value),
          ),
        if (kidRoom && widget.kids.isNotEmpty) ...[
          SizedBox(height: t.space.sm),
          Text('Child using this display', style: t.text.body.copyWith(fontWeight: FontWeight.w600)),
          Text('Lets her open her own full reward jar on this display.', style: t.text.label.copyWith(color: t.colors.inkSecondary)),
          for (final kid in widget.kids)
            DListRow(
              id: 'hub.device.${widget.id}.owner.${kid.id}',
              title: kid.name,
              toggled: _owner == kid.id,
              leading: Icon(
                _owner == kid.id ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: _owner == kid.id ? t.colors.accent : t.colors.inkTertiary,
              ),
              onTap: () => setState(() => _owner = kid.id),
            ),
        ],
        if (widget.allowAdmin) ...[
          SizedBox(height: t.space.sm),
          DSwitchRow(
            id: 'hub.device.${widget.id}.admin',
            title: 'Hub admin',
            subtitle: 'Can approve displays, remove devices and change Hub settings',
            value: _admin,
            onChanged: (v) => setState(() => _admin = v),
          ),
        ],
        SizedBox(height: t.space.lg),
        DButton(
          label: 'Save',
          id: 'hub.device.${widget.id}.save',
          expand: true,
          onPressed: (_role == null && !changedAdmin && !changedOwner) || needsOwner
              ? null
              : () => Navigator.of(context).pop((role: _role, admin: _admin, ownerProfileId: kidRoom ? _owner : null, setOwner: changedOwner || kidRoom)),
        ),
      ],
    );
  }
}

/// The Hub's backups (SPEC §8.7): the newest good one, the copy off the
/// Hub's disk and the weekly test restore — what a grown-up needs to trust
/// that a dead disk won't take the family's data.
class _BackupsGroup extends ConsumerWidget {
  const _BackupsGroup({required this.status, required this.onBackUpNow});

  final Map<String, Object?> status;
  final VoidCallback onBackUpNow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final time = ref.watch(householdTimeProvider);
    final h24 = ref.watch(clock24Provider);
    String when(Object? ms) {
      if (ms is! num) return '';
      final day = time.dateOfMs(ms.toInt());
      final today = time.today();
      final days = day.daysUntil(today);
      final date = days <= 6 ? relativeDayName(day, today) : monthDay(day);
      return '$date at ${formatTime(time.wall(ms.toInt()), h24: h24)}';
    }

    final lastMs = status['lastMs'];
    // Nightly at 03:30: older than a day and a half means a night was missed.
    final fresh = lastMs is num && time.nowMs() - lastMs.toInt() < const Duration(hours: 36).inMilliseconds;
    final error = status['error'];
    final copy = status['copy'] as Map<String, Object?>?;
    final restore = status['restore'] as Map<String, Object?>?;
    Icon icon(IconData i, {required bool ok}) => Icon(i, color: ok ? t.colors.success : t.colors.warning);

    return SettingsGroup(
      title: 'Backups',
      footer: 'Every night at 3:30, kept for about ten weeks (14 dailies and 8 weeklies).',
      children: [
        DListRow(
          id: 'hub.backup.last',
          title: 'Last backup',
          subtitle: [
            if (lastMs is num) '${when(lastMs)} · ${_size(status['lastBytes'])} · ${status['count']} kept' else 'None yet',
            if (error != null) 'the last one failed: $error',
          ].join(' · '),
          leading: icon(Icons.backup_rounded, ok: fresh && error == null),
        ),
        DListRow(
          id: 'hub.backup.copy',
          title: 'Copy off the Hub’s disk',
          subtitle: status['copyConfigured'] != true
              ? 'Not set up: the backups sit on the same disk as the data. Dearth wiki → Backups.'
              : copy == null
                  ? 'Set up; the first copy is made with tonight’s backup'
                  : copy['ok'] == true
                      ? '${copy['dir']} · ${when(copy['ms'])}'
                      : 'Failed ${when(copy['ms'])}: ${copy['error']}',
          leading: icon(Icons.cloud_sync_rounded, ok: copy?['ok'] == true),
        ),
        DListRow(
          id: 'hub.backup.restore',
          title: 'Weekly test restore',
          subtitle: restore == null
              ? 'Runs with the first nightly backup'
              : restore['ok'] == true
                  ? 'Passed ${when(restore['ms'])} · ${restore['rows']} rows'
                  : 'Failed ${when(restore['ms'])}: ${restore['error']}',
          leading: icon(Icons.fact_check_rounded, ok: restore?['ok'] == true),
        ),
        DListRow(
          id: 'hub.backup.now',
          title: 'Back up now',
          subtitle: 'Before a big change; kept apart from the nightly ones',
          leading: Icon(Icons.save_rounded, color: t.colors.accent),
          onTap: onBackUpNow,
        ),
      ],
    );
  }
}

String _size(Object? bytes) {
  final b = bytes is num ? bytes.toDouble() : 0.0;
  return b >= 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).ceil()} KB';
}

/// What a device's last telemetry says about it, in a few words (SPEC
/// FR-ADM-01, §12): slow frames, memory, and anything that needs a look.
List<String> deviceHealth(Object? telemetry) {
  if (telemetry is! Map) return const [];
  final frames = (telemetry['frames'] as num?)?.toInt() ?? 0;
  final slow = (telemetry['slowFrames'] as num?)?.toInt() ?? 0;
  return [
    if (frames >= 30) '${(slow * 100 / frames).round()} % slow frames',
    if (telemetry['p95Ms'] case final String p95 when frames >= 30) 'p95 $p95 ms',
    if (telemetry['rssMb'] case final num mb) '${mb.round()} MB',
    if (telemetry['clockSet'] == false) 'clock not set',
    if (telemetry['freekiosk'] == 'unauthorized') 'FreeKiosk key wrong',
    if (telemetry['freekiosk'] == 'unreachable') 'FreeKiosk not answering',
  ];
}
