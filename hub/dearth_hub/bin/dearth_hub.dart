import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

/// `dearth_hub [serve|healthcheck|enroll|approve|reset-admin|restore]`
Future<void> main(List<String> argv) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('seed-demo', negatable: false, help: 'Seed a demo household on first start')
    ..addOption('name', defaultsTo: 'Display', help: 'enroll: device name')
    ..addOption('role', defaultsTo: 'kitchen', help: 'enroll/approve: kitchen | kid_room | entry | personal')
    ..addOption('orientation', help: 'enroll: auto | landscape | portrait')
    ..addOption('blobs-dir', help: 'restore: folder of blobs to copy beside the backup database')
    ..addOption('secret-key-file', help: 'restore: file holding the Hub secret key (DEARTH_SECRET_KEY)')
    ..addFlag('allow-missing-blobs', negatable: false, help: 'restore: accept a backup whose referenced blobs are missing')
    ..addFlag('allow-unreadable-vault', negatable: false, help: 'restore: accept a backup whose encrypted secrets do not decrypt with this key')
    ..addFlag('admin', negatable: false, help: 'enroll/approve: grant admin');
  final args = parser.parse(argv);
  final command = args.rest.isEmpty ? 'serve' : args.rest.first;
  if (args['help'] as bool) {
    stdout.writeln(
      'Dearth Hub\n\nCommands:\n'
      '  serve                 run the Hub (default)\n'
      '  healthcheck           exit 0 when the local Hub answers\n'
      '  enroll                print a one-time enrollment code (pre-approved pairing)\n'
      '  approve <CODE>        approve a pending pairing code\n'
      '  reset-admin           print a new admin password\n'
      '  restore <backup.db>   restore a backup into a stopped Hub (keeps dearth.db.before-restore)\n'
      '                        options: --blobs-dir DIR, --secret-key-file PATH, --allow-missing-blobs,\n'
      '                        --allow-unreadable-vault\n\n${parser.usage}',
    );
    return;
  }

  const commands = {'serve', 'healthcheck', 'enroll', 'approve', 'reset-admin', 'restore'};
  if (!commands.contains(command)) {
    stderr.writeln('Unknown command: $command');
    stderr.writeln('usage: dearth_hub [serve|healthcheck|enroll|approve|reset-admin|restore] [options]');
    stderr.writeln(parser.usage);
    exit(2);
  }
  if (command == 'approve' && args.rest.length < 2) {
    stderr.writeln('usage: dearth_hub approve <CODE> [--role ROLE] [--admin]');
    exit(2);
  }
  if ((command == 'enroll' || command == 'approve') && args.wasParsed('role')) {
    final role = args['role'] as String;
    if (!DeviceRole.isAssignable(role)) {
      stderr.writeln('Unknown or unassignable device role: $role (expected ${DeviceRole.assignable.join(' | ')})');
      exit(2);
    }
  }

  final env = Platform.environment;
  if (command == 'healthcheck') {
    // Parse only host/port: HubConfig.fromEnvironment would prepare the data
    // directory and may generate secret.key, side effects a health probe must
    // not have (HUB-07).
    exit(await _healthcheck(env));
  }
  String? restoreKey;
  if (command == 'restore') {
    if (args.rest.length < 2) {
      stderr.writeln('usage: dearth_hub restore <backup.db> [--blobs-dir DIR] [--secret-key-file PATH] [--allow-missing-blobs] [--allow-unreadable-vault]');
      exit(2);
    }
    final keyFile = args['secret-key-file'] as String?;
    if (keyFile != null) {
      final f = File(keyFile);
      if (!f.existsSync()) {
        stderr.writeln('Secret key file not found: $keyFile');
        exit(2);
      }
      restoreKey = f.readAsStringSync().trim();
      if (restoreKey.isEmpty) {
        stderr.writeln('Secret key file is empty: $keyFile');
        exit(2);
      }
    }
    if (!_hasRestoreKey(env, restoreKey)) {
      stderr.writeln(
        'Restore requires the Hub secret key: pass --secret-key-file PATH (or set DEARTH_SECRET_KEY, '
        'DEARTH_SECRET_KEY_FILE, or keep an existing <dataDir>/secret.key).\n'
        'Refusing to generate a new key: encrypted integration secrets and the admin password in the backup '
        'would become undecryptable.',
      );
      exit(2);
    }
  }
  final configEnv = restoreKey == null ? env : ({...env, 'DEARTH_SECRET_KEY': restoreKey}..remove('DEARTH_SECRET_KEY_FILE'));
  // Parse and validate configuration first: it owns DEARTH_LOG_LEVEL too.
  final warnings = <String>[];
  final config = HubConfig.fromEnvironment(configEnv, warn: warnings.add);
  final level = config.logLevel.toUpperCase();
  Logger.root.level = Level.LEVELS.firstWhere((l) => l.name == level, orElse: () => Level.INFO);
  Logger.root.onRecord.listen((r) {
    final stack = r.stackTrace?.toString().trim();
    final line = jsonEncode({
      't': r.time.toUtc().toIso8601String(),
      'level': r.level.name.toLowerCase(),
      'logger': r.loggerName,
      'msg': r.message,
      if (r.error != null) 'error': '${r.error}',
      // Truncated stack trace for remote diagnosis (OPS-8).
      if (stack != null && stack.isNotEmpty) 'stack': stack.length > 4000 ? stack.substring(0, 4000) : stack,
    });
    (r.level >= Level.WARNING ? stderr : stdout).writeln(command == 'serve' ? line : r.message);
  });
  for (final w in warnings) {
    Logger('config').warning(w);
  }

  switch (command) {
    case 'restore':
      try {
        final summary = await restoreBackup(
          config,
          args.rest[1],
          blobsDir: args['blobs-dir'] as String?,
          allowMissingBlobs: args['allow-missing-blobs'] as bool,
          allowUnreadableVault: args['allow-unreadable-vault'] as bool,
        );
        stdout.writeln(jsonEncode(summary));
        if (summary['vaultDecryptable'] == false) {
          stderr.writeln(
            'WARNING: vaultDecryptable:false — encrypted secrets in the restored database cannot be decrypted '
            'with this secret key (--allow-unreadable-vault was given). Restore with the backup Hub\'s original key '
            '(--secret-key-file or DEARTH_SECRET_KEY); integrations and the admin password will stay unavailable.',
          );
        }
      } on Object catch (e) {
        stderr.writeln('Restore failed: $e');
        exit(1);
      }
    case 'enroll':
    case 'approve':
    case 'reset-admin':
      HubLock? lock;
      DearthDb? db;
      var failed = false;
      try {
        lock = await HubLock.acquire(config);
        await _refuseIfHubListening(config);
        final opened = openHubDatabase(path: config.dbPath, backupDir: config.backupDir);
        db = opened;
        final kernel = await HubKernel.open(opened);
        final auth = HubAuth(kernel, config, SecretVault(opened, config.secretKey, generated: config.secretKeyGenerated));
        if (command == 'enroll') {
          final code = await auth.enroll(
            name: args['name'] as String,
            role: args['role'] as String,
            admin: args['admin'] as bool,
            orientation: args['orientation'] as String?,
          );
          stdout.writeln(code);
        } else if (command == 'approve') {
          // Preserve the pending request's role/admin unless explicitly given:
          // the CLI's defaults must not silently turn a kid-room request into
          // a kitchen device (or drop admin) when the operator only approves.
          final role = args.wasParsed('role') ? args['role'] as String : null;
          final admin = args.wasParsed('admin') ? args['admin'] as bool : null;
          final ok = await auth.approve(args.rest[1], role: role, admin: admin);
          stdout.writeln(ok ? 'Approved.' : 'No pending pairing with that code.');
        } else {
          await SecretVault(opened, config.secretKey, generated: config.secretKeyGenerated).remove('admin:password');
          final pw = await auth.ensureAdminPassword();
          stdout.writeln(pw ?? 'DEARTH_ADMIN_PASSWORD is set; it wins.');
        }
      } on Object catch (e) {
        final label = command == 'enroll' ? 'Enroll' : (command == 'approve' ? 'Approve' : 'Reset admin');
        stderr.writeln('$label failed: $e');
        failed = true;
      } finally {
        if (db != null) await db.close();
        if (lock != null) await lock.release();
      }
      if (failed) exit(1);
    default:
      final hub = await DearthHub.start(config, seedDemo: args['seed-demo'] as bool || env['DEARTH_SEED_DEMO'] == '1');
      final shutdown = ShutdownController(onStop: hub.stop, onExit: exit);
      for (final signal in [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]) {
        signal.watch().listen(shutdown.handleSignal);
      }
      await shutdown.done;
      exit(0);
  }
}

/// Refuses when something is listening on any address the Hub may bind
/// (configured host, its resolved addresses, and loopback), matching the
/// restore safety check. The data-directory lock is primary; this also catches
/// an older Hub process without the advisory lock or one in another directory.
Future<void> _refuseIfHubListening(HubConfig config) async {
  if (config.port <= 0) return;
  final addresses = <InternetAddress>[];
  void add(InternetAddress a) {
    if (!addresses.any((x) => x.address == a.address && x.type == a.type)) addresses.add(a);
  }

  void addLoopbacks() {
    add(InternetAddress.loopbackIPv4);
    add(InternetAddress.loopbackIPv6);
  }

  final host = config.host.trim();
  final parsed = host.isEmpty ? null : InternetAddress.tryParse(host);
  if (parsed != null) {
    if (parsed.address == '0.0.0.0' || parsed.address == '::') {
      addLoopbacks();
    } else {
      add(parsed);
    }
  } else if (host.isNotEmpty) {
    try {
      for (final a in await InternetAddress.lookup(host)) {
        if (a.address == '0.0.0.0' || a.address == '::') {
          addLoopbacks();
        } else {
          add(a);
        }
      }
    } on SocketException {
      // An unresolvable host cannot be listening here; loopback check below.
    }
  }
  addLoopbacks();
  for (final address in addresses) {
    Socket? socket;
    try {
      socket = await Socket.connect(address, config.port, timeout: const Duration(milliseconds: 500));
      socket.destroy();
      throw StateError('A Hub is still listening on ${address.address}:${config.port}; stop it before running dearth_hub enroll, approve or reset-admin');
    } on StateError {
      rethrow;
    } on Object {
      socket?.destroy();
    }
  }
}

/// Handles SIGINT/SIGTERM for `serve`: the first asks the Hub to stop
/// gracefully and waits for its cleanup; a second while shutdown is still
/// running logs clearly and forces an immediate exit, so a stuck job or slow
/// client cannot leave an operator with an unresponsive process.
class ShutdownController {
  ShutdownController({required this.onStop, required this.onExit, Logger? log}) : _log = log ?? Logger('hub');

  final Future<void> Function() onStop;
  final void Function(int code) onExit;
  final Logger _log;
  final _done = Completer<void>();
  bool _stopping = false;

  Future<void> get done => _done.future;
  bool get stopping => _stopping;

  void handleSignal(ProcessSignal signal) {
    if (_stopping) {
      _log.severe('Second ${_signalName(signal)} received during shutdown; forcing immediate exit (cleanup may be incomplete)');
      onExit(signal == ProcessSignal.sigint ? 130 : 143);
      return;
    }
    _stopping = true;
    _log.info('Shutting down (${_signalName(signal)}); send again to force exit');
    // Wait until in-flight requests/jobs have settled and the database,
    // fetchers and data-directory lock are released before exiting (HUB-2).
    unawaited(() async {
      try {
        await onStop();
      } on Object catch (e, st) {
        _log.severe('Shutdown failed', e, st);
      }
      if (!_done.isCompleted) _done.complete();
    }());
  }

  static String _signalName(ProcessSignal signal) => switch (signal) {
        ProcessSignal.sigint => 'SIGINT',
        ProcessSignal.sigterm => 'SIGTERM',
        _ => '$signal',
      };
}

/// Probes the Hub's `/api/health` at the address it was configured to bind
/// (`DEARTH_HOST`/`DEARTH_PORT`) without reading or creating any Hub files
/// (HUB-07). Returns 0 only for HTTP 200.
Future<int> _healthcheck(Map<String, String> env) async {
  final client = HttpClient();
  try {
    final target = HubConfig.healthcheckTarget(env);
    final req = await client.getUrl(healthcheckUrl(host: target.host, port: target.port)).timeout(const Duration(seconds: 5));
    final res = await req.close().timeout(const Duration(seconds: 5));
    return res.statusCode == 200 ? 0 : 1;
  } on Object {
    return 1;
  } finally {
    client.close(force: true);
  }
}

/// Whether a restore has a key to use instead of generating a fresh
/// secret.key in the data directory. Mirrors config precedence so a fresh
/// directory without any configured key is refused loudly before anything is
/// written.
bool _hasRestoreKey(Map<String, String> env, String? override) {
  if (override != null && override.trim().isNotEmpty) return true;
  String? get(String key) {
    final v = env[key]?.trim();
    return v == null || v.isEmpty ? null : v;
  }

  if (get('DEARTH_SECRET_KEY') != null) return true;
  final file = get('DEARTH_SECRET_KEY_FILE');
  if (file != null) {
    final f = File(file);
    if (f.existsSync() && f.readAsStringSync().trim().isNotEmpty) return true;
  }
  final rawDir = get('DEARTH_DATA_DIR');
  final dataDir = p.normalize(p.absolute(rawDir ?? p.join(Directory.current.path, 'data')));
  final local = File(p.join(dataDir, 'secret.key'));
  return local.existsSync() && local.readAsStringSync().trim().isNotEmpty;
}
