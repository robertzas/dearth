import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:path/path.dart' as p;

/// Hub configuration from environment variables (SPEC §14.5).
class HubConfig {
  HubConfig({
    required this.dataDir,
    required String secretKey,
    this.publicUrl,
    this.lanUrls = const [],
    this.port = 8080,
    this.host = '0.0.0.0',
    this.fakeProviders = false,
    this.webDir,
    this.adminPassword,
    this.photoDirs = const [],
    this.musicDirs = const [],
    this.logLevel = 'info',
    this.autoApprove = false,
    this.allowUnreadableSecrets = false,
    this.contact = 'dearth-hub',
    this.jobsEnabled = true,
    this.useVips = true,
    this.updaterUrl,
    this.updaterToken,
    this.backupCopyDir,
    this.trustedProxies = const [],
    this.secretKeyGenerated = false,
  }) : secretKey = validateSecretKey(secretKey);

  /// Minimum size of the master HMAC/vault key (SEC-6).
  static const int minSecretBytes = 32;

  /// Rejects empty, short or obvious placeholder secrets (SEC-6). Repeated
  /// hex/ASCII test keys of at least [minSecretBytes] stay accepted.
  static String validateSecretKey(String raw, {String source = 'DEARTH_SECRET_KEY'}) {
    final value = raw.trim();
    if (value.isEmpty) throw FormatException('$source is empty; set a random secret of at least $minSecretBytes characters');
    if (utf8.encode(value).length < minSecretBytes) {
      throw FormatException('$source is too short (need at least $minSecretBytes bytes; got ${utf8.encode(value).length})');
    }
    final lower = value.toLowerCase();
    const placeholders = {
      'change-me', 'change_me', 'changeme', 'replace-me', 'replace_me', 'replaceme', //
      'password', 'secret', 'dearth', 'default', 'letmein', 'insecure', 'development',
      'your-secret-key', 'your_secret_key', 'your-secret', 'my-secret-key', 'example',
    };
    if (placeholders.any((p) => lower == p || lower.contains(p))) {
      throw FormatException('$source looks like a placeholder; generate a random secret (for example: openssl rand -hex 32)');
    }
    return value;
  }

  /// Reads `DEARTH_*` variables. A missing secret key is generated once and
  /// kept in `<data>/secret.key` (with a warning to set it explicitly).
  /// An explicitly configured secret source that is missing/empty fails
  /// closed: silently generating a new key would orphan encrypted secrets.
  static HubConfig fromEnvironment(Map<String, String> env, {void Function(String)? warn}) {
    String? get(String k) {
      final v = env[k]?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    bool flag(String k) => const {'1', 'true', 'yes', 'on'}.contains(get(k)?.toLowerCase());
    String? fileValue(String key, {bool required = false}) {
      if (!env.containsKey(key)) return null;
      final path = get(key);
      if (path == null) {
        if (required) throw FormatException('$key is set but empty');
        warn?.call('$key is empty; ignoring it.');
        return null;
      }
      final f = File(path);
      if (!f.existsSync()) {
        if (required) throw FormatException('$key points at $path, which does not exist');
        warn?.call('$key points at $path, which does not exist; ignoring it.');
        return null;
      }
      final String raw;
      try {
        raw = f.readAsStringSync();
      } on FileSystemException catch (e) {
        if (required) throw FormatException('$key at $path could not be read: ${e.message}');
        warn?.call('$key at $path could not be read: ${e.message}; ignoring it.');
        return null;
      }
      final v = raw.trim();
      if (v.isEmpty) {
        if (required) throw FormatException('$key at $path is empty');
        warn?.call('$key at $path is empty; ignoring it.');
        return null;
      }
      return v;
    }

    List<String> urls(String k) {
      final raw = get(k);
      if (raw == null) return const [];
      final out = <String>[];
      for (final part in raw.split(RegExp(r'[,\n]+'))) {
        final s = part.trim();
        if (s.isEmpty) continue;
        final uri = Uri.tryParse(s);
        if (uri == null ||
            !const {'http', 'https'}.contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            (uri.path.isNotEmpty && uri.path != '/') ||
            uri.hasQuery ||
            uri.hasFragment) {
          warn?.call('Ignoring $k entry "$s": expected an origin like http://10.0.1.20:8080 (no path, query or userinfo).');
          continue;
        }
        final origin = _origin(uri);
        if (!out.contains(origin)) out.add(origin);
      }
      return out;
    }

    List<String> paths(String k) {
      final raw = get(k);
      if (raw == null) return const [];
      final sep = Platform.isWindows ? RegExp(r'[;,\n]+') : RegExp(r'[:,\n]+');
      return [
        for (final s in raw.split(sep))
          if (s.trim().isNotEmpty) s.trim(),
      ];
    }

    // Fail closed until Postgres is implemented: silently falling back to
    // SQLite on another disk would lose the operator's chosen database setup.
    if (get('DEARTH_DB_URL') != null) {
      throw const FormatException(
        'DEARTH_DB_URL is set but Postgres is planned and not implemented yet (ROADMAP OWN-3). '
        'Unset DEARTH_DB_URL to use SQLite.',
      );
    }

    final dataDir = p.normalize(p.absolute(get('DEARTH_DATA_DIR') ?? p.join(Directory.current.path, 'data')));
    _preparePrivateDirectory(Directory(dataDir));

    final rawSecret = env['DEARTH_SECRET_KEY'];
    var secret = rawSecret == null ? null : validateSecretKey(rawSecret);
    var secretGenerated = false;
    if (env.containsKey('DEARTH_SECRET_KEY_FILE')) {
      final fromFile = fileValue('DEARTH_SECRET_KEY_FILE', required: true)!;
      secret ??= validateSecretKey(fromFile, source: 'DEARTH_SECRET_KEY_FILE');
    }
    final keyFile = File(p.join(dataDir, 'secret.key'));
    if (secret == null) {
      if (keyFile.existsSync()) {
        _tightenSecretKey(keyFile, warn);
        final raw = keyFile.readAsStringSync().trim();
        if (raw.isEmpty) throw FormatException('${keyFile.path} is empty; restore the original secret key or remove the file to generate a new one');
        secret = validateSecretKey(raw, source: keyFile.path);
        secretGenerated = true;
      } else {
        final generated = randomToken();
        final concurrent = _writeSecretKeyAtomically(keyFile, generated, warn);
        if (concurrent != null) {
          secret = validateSecretKey(concurrent, source: keyFile.path);
        } else {
          secret = generated;
          warn?.call('DEARTH_SECRET_KEY not set; generated ${keyFile.path}. Back it up: encrypted integration secrets need it.');
        }
        secretGenerated = true;
      }
    } else if (keyFile.existsSync()) {
      // Keep an old on-disk key private even when the secret came from env.
      _tightenSecretKey(keyFile, warn);
    }

    final port = _parsePort(env['DEARTH_PORT']);

    final logAllowed = {'all', 'finest', 'finer', 'fine', 'config', 'info', 'warning', 'severe', 'shout', 'off'};
    var logLevel = (get('DEARTH_LOG_LEVEL') ?? 'info').toLowerCase();
    if (!logAllowed.contains(logLevel)) {
      warn?.call('Unknown DEARTH_LOG_LEVEL "$logLevel"; using info.');
      logLevel = 'info';
    }

    final fakeProviders = flag('DEARTH_FAKE_PROVIDERS');
    final adminFile = env.containsKey('DEARTH_ADMIN_PASSWORD_FILE') ? fileValue('DEARTH_ADMIN_PASSWORD_FILE', required: true) : null;
    final adminPassword = get('DEARTH_ADMIN_PASSWORD') ?? adminFile;
    if (adminPassword != null) {
      final weak = weakAdminReason(adminPassword);
      if (weak != null) {
        if (flag('DEARTH_ALLOW_WEAK_ADMIN') || fakeProviders) {
          warn?.call('DEARTH_ADMIN_PASSWORD is weak ($weak); allowed because this is a development/fake-provider Hub.');
        } else {
          throw FormatException(
            'DEARTH_ADMIN_PASSWORD is rejected ($weak). Use a passphrase of at least 8 characters, '
            'or set DEARTH_ALLOW_WEAK_ADMIN=1 for a local test Hub.',
          );
        }
      }
    }

    var contact = get('DEARTH_CONTACT');
    if (contact != null && _placeholderContact(contact)) {
      warn?.call('Ignoring placeholder DEARTH_CONTACT="$contact"; set a real contact for the NWS User-Agent.');
      contact = null;
    }

    var backupCopyDir = get('DEARTH_BACKUP_COPY_DIR');
    if (backupCopyDir != null) {
      final norm = p.normalize(p.absolute(backupCopyDir));
      if (norm == dataDir || p.isWithin(dataDir, norm)) {
        warn?.call('Ignoring DEARTH_BACKUP_COPY_DIR=$backupCopyDir: it is inside DEARTH_DATA_DIR, so it would not be an off-box copy.');
        backupCopyDir = null;
      }
    }

    final allowUnreadableSecrets = flag('DEARTH_ALLOW_UNREADABLE_SECRETS');
    if (allowUnreadableSecrets) {
      warn?.call('DEARTH_ALLOW_UNREADABLE_SECRETS is enabled: existing secrets that cannot be decrypted will be unavailable; restore the original DEARTH_SECRET_KEY.');
    }

    final trustedProxies = <String>[];
    for (final raw in (get('DEARTH_TRUSTED_PROXIES') ?? '').split(RegExp(r'[,\n]+'))) {
      final s = raw.trim();
      if (s.isEmpty) continue;
      if (_validProxy(s)) {
        trustedProxies.add(s);
      } else {
        warn?.call('Ignoring DEARTH_TRUSTED_PROXIES entry "$s": expected an IP address or CIDR.');
      }
    }

    final updaterUrl = _originOrWarn('DEARTH_UPDATER_URL', get('DEARTH_UPDATER_URL'), warn: warn);
    // Fail closed like the other secret files: silently ignoring a missing or
    // unreadable token would disable self-updates. The file is checked even
    // when an inline token is set, matching the admin-password contract.
    final updaterTokenFile = fileValue('DEARTH_UPDATER_TOKEN_FILE', required: true);

    return HubConfig(
      dataDir: dataDir,
      secretKey: secret,
      secretKeyGenerated: secretGenerated,
      publicUrl: publicOrigin(get('DEARTH_PUBLIC_URL'), warn: warn),
      lanUrls: urls('DEARTH_LAN_URLS'),
      port: port,
      host: get('DEARTH_HOST') ?? '0.0.0.0',
      fakeProviders: fakeProviders,
      webDir: get('DEARTH_WEB_DIR') ?? _bundledWebDir(),
      adminPassword: adminPassword,
      photoDirs: paths('DEARTH_PHOTO_DIRS'),
      musicDirs: paths('DEARTH_MUSIC_DIRS'),
      logLevel: logLevel,
      autoApprove: flag('DEARTH_AUTO_APPROVE'),
      allowUnreadableSecrets: allowUnreadableSecrets,
      contact: contact ?? 'dearth-hub',
      jobsEnabled: !flag('DEARTH_DISABLE_JOBS'),
      updaterUrl: updaterUrl,
      updaterToken: get('DEARTH_UPDATER_TOKEN') ?? updaterTokenFile,
      backupCopyDir: backupCopyDir,
      trustedProxies: trustedProxies,
    );
  }

  static int _parsePort(String? raw) {
    final portRaw = raw?.trim();
    if (portRaw == null || portRaw.isEmpty) return 8080;
    final port = int.tryParse(portRaw);
    if (port == null || port < 1 || port > 65535) {
      throw FormatException('DEARTH_PORT must be a number from 1 to 65535 (got "$portRaw")');
    }
    return port;
  }

  /// The bind host and port needed by `dearth-hub healthcheck`, parsed without
  /// touching the data directory or secret key the way [fromEnvironment] does
  /// (HUB-07).
  static ({String host, int port}) healthcheckTarget(Map<String, String> env) {
    final rawHost = env['DEARTH_HOST']?.trim();
    return (host: rawHost == null || rawHost.isEmpty ? '0.0.0.0' : rawHost, port: _parsePort(env['DEARTH_PORT']));
  }

  static bool _validProxy(String raw) {
    if (raw.isEmpty) return false;
    final parts = raw.split('/');
    if (parts.length > 2) return false;
    final ip = InternetAddress.tryParse(parts[0]);
    if (ip == null) return false;
    if (parts.length == 2) {
      final bits = int.tryParse(parts[1]);
      final max = ip.type == InternetAddressType.IPv4 ? 32 : 128;
      if (bits == null || bits < 0 || bits > max) return false;
    }
    return true;
  }

  static String _origin(Uri uri) {
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return uri.hasPort ? '${uri.scheme}://$host:${uri.port}' : '${uri.scheme}://$host';
  }

  static String? _originOrWarn(String key, String? raw, {void Function(String)? warn}) {
    if (raw == null) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || !const {'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
      warn?.call('Ignoring $key="$raw": expected an http(s) origin.');
      return null;
    }
    return _origin(uri);
  }

  static bool _placeholderContact(String v) {
    final s = v.toLowerCase();
    return s.contains('example.com') || s.contains('example.org') || s.contains('you@') || s == 'dearth-hub';
  }

  /// Why [password] is not acceptable as a real Hub admin password, or null.
  static String? weakAdminReason(String password) {
    final p = password.trim();
    const placeholders = {'change-me', 'change_me', 'changeme', 'password', 'admin', 'dearth', 'secret', 'default', 'letmein', '1234', '12345678'};
    if (placeholders.contains(p.toLowerCase())) return 'it is a placeholder or common password';
    if (p.length < 8) return 'it is shorter than 8 characters';
    if (p.toLowerCase().contains('change-me') || p.toLowerCase() == 'replace-me') return 'it is a placeholder';
    return null;
  }

  /// `DEARTH_PUBLIC_URL` when it can be the Hub's own address, else null.
  /// Older `.env.example` copies set `https://dearth.example.com`; taken at
  /// its word, it sent Google sign-in to a domain nobody owns and hid the
  /// paste-back flow that lets a Hub stay off the internet (SPEC §13.2).
  /// Reserved example names (RFC 2606, RFC 6761) and non-web schemes count
  /// as unset.
  static String? publicOrigin(String? raw, {void Function(String)? warn}) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    final host = uri?.host.toLowerCase() ?? '';
    final tld = host.split('.').last;
    final placeholder = host.isEmpty || const {'example', 'invalid', 'test'}.contains(tld) || RegExp(r'(^|\.)example\.(com|net|org)$').hasMatch(host);
    final badShape = uri == null || !const {'http', 'https'}.contains(uri.scheme) || uri.userInfo.isNotEmpty || (uri.path.isNotEmpty && uri.path != '/') || uri.hasQuery || uri.hasFragment;
    if (placeholder || badShape) {
      warn?.call(
        'Ignoring DEARTH_PUBLIC_URL=$raw: it is a placeholder, not a web address or not a bare origin. Remove it from .env; '
        'Google sign-in uses the paste-back flow, which needs no public address (Dearth wiki → Google Calendar).',
      );
      return null;
    }
    return _origin(uri);
  }

  /// The web app shipped next to the binary in release archives
  /// (`bundle/bin/dearth_hub` + `bundle/web/`).
  static String? _bundledWebDir() {
    try {
      final dir = p.join(p.dirname(Platform.resolvedExecutable), '..', 'web');
      return File(p.join(dir, 'index.html')).existsSync() ? p.normalize(dir) : null;
    } on Object {
      return null;
    }
  }

  final String dataDir;
  final String secretKey;

  /// True only when [secretKey] came from the Hub's own generated
  /// `<dataDir>/secret.key`. Keys from `DEARTH_SECRET_KEY`/`_FILE` or direct
  /// construction are treated as chosen and stretched by [SecretVault], even
  /// if they are 64 hex characters (finding 10).
  final bool secretKeyGenerated;

  /// Public HTTPS origin (OAuth redirects, webhooks, PWA).
  final String? publicUrl;
  final List<String> lanUrls;
  final int port;
  final String host;

  /// Deterministic providers for demos and E2E (no network).
  final bool fakeProviders;
  final String? webDir;
  final String? adminPassword;
  final List<String> photoDirs;
  final List<String> musicDirs;
  final String logLevel;

  /// Auto-approve every pairing request (development / E2E only).
  final bool autoApprove;

  /// Start even when existing vault rows cannot be decrypted with this key
  /// (`DEARTH_ALLOW_UNREADABLE_SECRETS=1`, an explicit emergency override).
  /// The admin secret is still never overwritten (HUB-05).
  final bool allowUnreadableSecrets;

  final String contact;
  final bool jobsEnabled;

  /// Resize and blur images with libvips when it is installed. The Hub
  /// built into the app (SPEC §7.2 Solo mode) turns this off: phones and
  /// frames have no `vips`, and iOS can't start processes at all.
  final bool useVips;

  /// The Watchtower beside the Hub in `compose.yml`, which pulls the new
  /// image and recreates the Hub's container when the Hub asks (SPEC
  /// §15.3), and its HTTP API token. Without them the Hub can tell that a
  /// release is out but not install it.
  final String? updaterUrl;
  final String? updaterToken;
  bool get canSelfUpdate => updaterUrl != null && updaterToken != null;

  /// A folder off the Hub's own disk (a mounted NAS share) that gets a copy
  /// of every nightly backup and the blobs (SPEC §8.7): a dead disk would
  /// otherwise take the data and its backups together.
  final String? backupCopyDir;

  /// Reverse-proxy peers whose `X-Forwarded-For` / `Forwarded` header is
  /// trusted to name the real caller (SEC-8/OPS-10). Empty: never trust them.
  final List<String> trustedProxies;

  String get blobDir => p.join(dataDir, 'blobs');
  String get backupDir => p.join(dataDir, 'backups');
  String get dbPath => p.join(dataDir, 'dearth.db');
  bool get hasHttpsPublicUrl => publicUrl?.startsWith('https://') ?? false;
}

/// The host a local healthcheck connects to for a Hub bound to [bindHost].
/// Wildcard binds listen on all interfaces, so loopback IPv4 is reachable;
/// any specific loopback/LAN address is only listening on itself (HUB-07).
String healthcheckHost(String bindHost) {
  final host = bindHost.trim();
  if (host.isEmpty || host == '0.0.0.0' || host == '::' || host == '[::]') return '127.0.0.1';
  return host;
}

/// The local `/api/health` URL for a Hub bound to [host]:[port], bracketing
/// IPv6 literals in the authority (HUB-07).
Uri healthcheckUrl({required String host, required int port}) {
  final target = healthcheckHost(host);
  final authority = target.contains(':') && !target.startsWith('[') ? '[$target]' : target;
  return Uri.parse('http://$authority:$port/api/health');
}

bool get _isPosix => !Platform.isWindows;

bool _chmodSync(String path, String mode) {
  if (!_isPosix) return true;
  try {
    return Process.runSync('chmod', [mode, path]).exitCode == 0;
  } on Object {
    return false;
  }
}

/// Creates [dir] (and missing parents) with mode 0700 from the moment it
/// exists on POSIX, and tightens an existing directory to 0700. The Hub data
/// folder holds the secret key, SQLite database and backups (SEC-6/SPEC §14.5).
void _preparePrivateDirectory(Directory dir) {
  if (!_isPosix) {
    dir.createSync(recursive: true);
    return;
  }
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0 || !_chmodSync(dir.path, '700')) {
    throw FileSystemException('Could not protect the Hub data directory', dir.path);
  }
}

void _tightenSecretKey(File file, void Function(String)? warn) {
  if (_isPosix && !_chmodSync(file.path, '600')) {
    warn?.call('Could not restrict ${file.path} to mode 600');
  }
}

/// Creates an empty [file] at mode 0600 from the first moment it exists on
/// POSIX (exclusive create). Returns false when [file] already exists.
bool _createPrivateEmptyFile(File file) {
  if (_isPosix) {
    final r = Process.runSync('sh', ['-c', r'umask 077 && set -C && : > "$1"', 'dearth-private-file', file.path]);
    if (r.exitCode == 0) return true;
    if (file.existsSync()) return false;
    throw FileSystemException('Could not create a private file', file.path);
  }
  try {
    file.createSync(exclusive: true);
    return true;
  } on FileSystemException {
    if (file.existsSync()) return false;
    rethrow;
  }
}

/// Writes a generated secret to a private temp file and publishes it without
/// clobbering a concurrent winner. Returns the existing key if another process
/// created `secret.key` first, else null.
String? _writeSecretKeyAtomically(File target, String secret, void Function(String)? warn) {
  final tmp = File(p.join(target.parent.path, '.secret.key.$pid.${DateTime.now().microsecondsSinceEpoch}.${randomToken(bytes: 4)}.tmp'));
  try {
    if (!_createPrivateEmptyFile(tmp)) throw FileSystemException('Could not create a private secret temp file', tmp.path);
    if (_isPosix && !_chmodSync(tmp.path, '600')) {
      throw FileSystemException('Could not restrict the secret key temp file to mode 600', tmp.path);
    }
    tmp.writeAsStringSync(secret, flush: true);
    if (!_isPosix) {
      try {
        target.createSync(exclusive: true);
      } on FileSystemException {
        if (target.existsSync()) return target.readAsStringSync().trim();
        rethrow;
      }
      target.writeAsStringSync(secret, flush: true);
      return null;
    }
    // A hard link fails if target already exists: atomic no-clobber publish.
    final link = Process.runSync('ln', [tmp.path, target.path]);
    if (link.exitCode != 0) {
      if (target.existsSync()) return target.readAsStringSync().trim();
      throw FileSystemException('Could not install ${target.path}', target.path);
    }
    if (!_chmodSync(target.path, '600')) warn?.call('Could not restrict ${target.path} to mode 600');
    return null;
  } finally {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } on Object {
      // Best effort cleanup; the published link is independent of the temp.
    }
  }
}
