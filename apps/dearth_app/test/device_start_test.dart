import 'dart:async';
import 'dart:io';

import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/core/device_start.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Counts the reads: on the web each is a round trip to a worker.
class _Reads extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    count++;
    return super.runSelect(executor, statement, args);
  }
}

typedef _Memory = ({int ramMb, bool lowRam});

/// The first frame: what it reads, the effects it is drawn with, and what the
/// page shows before it (SPEC §12.8).
void main() {
  late DearthDb db;
  late _Reads reads;
  setUp(() {
    reads = _Reads();
    db = DearthDb(NativeDatabase.memory().interceptWith(reads));
  });
  tearDown(() => db.close());

  SessionStore sessions() => SessionStore(db, secure: false);

  test('SPEC §12.8: everything the first frame needs comes in three reads', () async {
    const session = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'one', admin: true, deviceName: 'Kitchen');
    await sessions().save(session);
    await db.kvSet(StartKeys.nodeId, 'dnode');
    await db.kvSet(StartKeys.calendarView, 'month');
    await db.kvSet(StartKeys.perfTier, 't1');
    reads.count = 0;

    final start = await DeviceStart.read(db, sessions());

    expect(reads.count, 3, reason: 'the keys, the newest stamp and the household');
    expect(start.session, session);
    expect((start.nodeId, start.clock.node), ('dnode', 'dnode'));
    expect((start.calendarView, start.perfTier, start.privacy), ('month', 't1', false));
    expect(start.household, isNull);
  });

  test('FR-DSP-01: a stored privacy request is read before the first frame, and a corrupt value fails closed', () async {
    await db.kvSet(StartKeys.privacy, 'true');
    expect((await DeviceStart.read(db, sessions())).privacy, isTrue);
    await db.kvSet(StartKeys.privacy, 'false');
    expect((await DeviceStart.read(db, sessions())).privacy, isFalse);
    await db.kvSet(StartKeys.privacy, 'garbage');
    expect((await DeviceStart.read(db, sessions())).privacy, isTrue, reason: 'unknown means private, never the family UI');
  });

  test('SPEC §12.8: a new device gets a node id and keeps it', () async {
    final first = await DeviceStart.read(db, sessions());
    expect(first.session, const Session());
    expect(first.perfTier, isNull);
    expect((await DeviceStart.read(db, sessions())).nodeId, first.nodeId);
  });

  group('SPEC §6.2: the performance tier', () {
    late Completer<_Memory?> memory;
    setUp(() => memory = Completer());

    /// The tiers a start goes through, as the theme sees them.
    Future<(ProviderContainer, List<PerfTier>)> start() async {
      final saved = parseTier((await DeviceStart.read(db, sessions())).perfTier);
      final c = ProviderContainer(overrides: [
        dbProvider.overrideWithValue(db),
        sessionStoreProvider.overrideWith((ref) => SessionStore(db, secure: false)),
        savedTierProvider.overrideWithValue(saved),
        deviceMemoryProvider.overrideWith((ref) => memory.future),
      ]);
      addTearDown(c.dispose);
      final seen = <PerfTier>[];
      c.listen(perfTierProvider, (_, t) => seen.add(t), fireImmediately: true);
      c.listen(rememberTierProvider, (_, _) {});
      return (c, seen);
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 100));

    test('a weak display starts at the tier of last time and never leaves it', () async {
      final (_, first) = await start();
      await settle();
      expect(await db.kvGet(StartKeys.perfTier), isNull, reason: 'a guess is not saved');
      memory.complete((ramMb: 2048, lowRam: false));
      await settle();
      expect(first.last, PerfTier.t1);
      expect(await db.kvGet(StartKeys.perfTier), 't1');

      memory = Completer();
      final (_, second) = await start();
      await settle();
      memory.complete((ramMb: 2048, lowRam: false));
      await settle();
      expect(second, [PerfTier.t1]);
    });

    test('a saved tier that no longer fits gives way, and the new one is saved', () async {
      await db.kvSet(StartKeys.perfTier, 't1');
      final (_, seen) = await start();
      memory.complete((ramMb: 4096, lowRam: false));
      await settle();
      expect(seen, [PerfTier.t1, PerfTier.t2]);
      expect(await db.kvGet(StartKeys.perfTier), 't2');
    });

    test('starting over wipes the database, not the tier', () async {
      memory.complete((ramMb: 2048, lowRam: false));
      final (c, _) = await start();
      await settle();
      await sessions().wipe();
      expect(await db.kvGet(StartKeys.perfTier), isNull);
      await c.read(sessionProvider.notifier).set(const Session(mode: SessionMode.demo));
      await settle();
      expect(await db.kvGet(StartKeys.perfTier), 't1');
    });
  });

  test("the web page's splash is the app icon", () {
    List<String> shapes(String path) => [
          for (final m in RegExp(r'<(?:rect|path|g|ellipse) [^>]*>').allMatches(File(path).readAsStringSync())) m[0]!,
        ];
    final icon = shapes('../../tool/icons/dearth_icon.svg');
    expect(icon, hasLength(9));
    expect(shapes('web/index.html'), icon);
  });
}
