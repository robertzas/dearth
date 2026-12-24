import 'dart:async';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/features/toybox/game_host.dart';
import 'package:dearth_app/features/toybox/games/registry.dart';
import 'package:dearth_app/features/toybox/toybox_data.dart';
import 'package:dearth_app/features/toybox/toybox_screen.dart';
import 'package:dearth_app/shared/face_photo.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'app_harness.dart';

/// Opens [game] from Ava's Toybox on the demo household (she is 2½), at a
/// pinned [level] when given (every game is on by default).
/// Fails unless the game opened.
Future<AppHarness> openToyboxGame(WidgetTester tester, String game, {RecordingSound? sound, int? level, Size size = const Size(1920, 1080), List<String> faces = const [], List<Override> overrides = const []}) async {
  final h = await AppHarness.demo(tester, sound: sound ?? RecordingSound(), size: size, overrides: overrides);
  final settings = ToyboxSettings(pins: {'p-ava.$game': ?level});
  await h.write((w) => [
        settingOp(w, SettingKeys.toybox, settings.toJson()),
        // Face photos for these profiles (Who's That?); no Hub, so they draw as emoji.
        for (final id in faces) w.op('profiles', id, {'avatar_blob': testFace(id)}),
      ]);
  h.container.read(routerProvider).go('/toybox');
  await h.settle();
  // On small screens the tile can be below the fold, where a tap misses
  // and the test would quietly go on looking at the launcher. The grid is
  // lazy, so drag it until the tile is built and visible, then scroll it
  // fully into view.
  final tile = byId('toybox.game.$game');
  // The launcher's grid, not the page around it (every game is on, so the
  // grid is long, and other scrollables share the screen).
  await tester.dragUntilVisible(tile, find.descendant(of: find.byType(GridView), matching: find.byType(Scrollable)).first, const Offset(0, -180), maxIteration: 60);
  await tester.ensureVisible(tile);
  await h.settle();
  await tester.tap(tile);
  await h.settle();
  expect(byId('game.$game'), findsOneWidget, reason: '$game should be open');
  return h;
}

/// Opens each (game, level) of [games] in turn at [size] and fails on any
/// layout error (an overflow throws). The app boots once for all of them:
/// booting and seeding the demo household is most of what opening a game
/// costs, so a game is pushed over the Toybox and popped again instead.
Future<void> expectGamesLayOut(WidgetTester tester, List<(String, int)> games, {required Size size}) async {
  final h = await AppHarness.demo(tester, size: size);
  h.container.read(routerProvider).go('/toybox');
  await h.settle();
  final ava = (await tester.runAsync(() => (h.db.select(h.db.profiles)..where((p) => p.id.equals('p-ava'))).getSingle()))!;
  for (final (game, level) in games) {
    final navigator = await pushToyboxGame(h, ava, gameById(game)!, level, frames: 5);
    await tester.pump(const Duration(seconds: 1));
    // An overflow would have been thrown as a layout error.
    expect(tester.takeException(), isNull, reason: '$game $level at ${size.width.toInt()}×${size.height.toInt()}');
    navigator.pop();
    await h.settle(3);
  }
  await h.shutdown();
}

/// Pushes [game] at [level] over the open Toybox and returns the navigator to
/// pop it from: booting the app again for each game would take most of a
/// test's time.
Future<NavigatorState> pushToyboxGame(AppHarness h, Profile kid, GameInfo game, int level, {int frames = 3}) async {
  final tester = h.tester;
  await h.write((w) => [settingOp(w, SettingKeys.toybox, ToyboxSettings(pins: {'${kid.id}.${game.id}': level}).toJson())]);
  final navigator = Navigator.of(tester.element(find.byType(ToyboxScreen)), rootNavigator: true);
  unawaited(navigator.push<void>(PageRouteBuilder<void>(pageBuilder: (_, _, _) => GameScreen(game: game, kid: kid))));
  await h.settle(frames);
  expect(byId('game.${game.id}'), findsOneWidget, reason: '${game.id} should be open');
  expect(tester.state<GameScreenState>(find.byType(GameScreen)).debugLevel, level, reason: '${game.id} opened at its pinned level');
  return navigator;
}

/// Leaves the open game by its home button and opens [game], as on her next
/// visit.
Future<void> visitAgain(AppHarness h, String game, {int level = 1}) async {
  final kid = h.tester.widget<GameScreen>(find.byType(GameScreen)).kid;
  await h.tester.tap(byId('game.home'));
  await h.settle();
  expect(find.byType(GameScreen), findsNothing);
  await pushToyboxGame(h, kid, gameById(game)!, level, frames: 8);
}

/// Ava's Toybox, with a face for everyone (Who's That?), and Ava, for tests
/// that go through every game.
Future<(AppHarness, Profile)> openToybox(WidgetTester tester, {RecordingSound? sound}) async {
  final h = await AppHarness.demo(tester, sound: sound ?? RecordingSound());
  final people = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
  await h.write((w) => [for (final p in people) w.op('profiles', p.id, {'avatar_blob': testFace(p.id)})]);
  h.container.read(routerProvider).go('/toybox');
  await h.settle();
  return (h, people.firstWhere((p) => p.id == 'p-ava'));
}

/// The games with a playfield, dealt into [parts] tests: CI's shards share
/// them.
List<GameInfo> toyboxPart(int k, int parts) => [for (final (i, g) in kGames.where((g) => kGameBuilders.containsKey(g.id)).indexed) if (i % parts == k) g];

/// Every recorded round, oldest first, as (game, level, result).
Future<List<(String, int, String)>> toyboxRounds(AppHarness h) async {
  final events = (await h.tester.runAsync(() => (h.db.select(h.db.gameEvents)..orderBy([(e) => OrderingTerm.asc(e.atMs)])).get()))!;
  return [for (final e in events) (e.game, e.level, e.result)];
}

/// A face crop for profile [id] with no photo behind it.
String testFace(String id) => FaceCrop('face-$id', aspect: 1, x: 0, y: 0, w: 1).encode();
