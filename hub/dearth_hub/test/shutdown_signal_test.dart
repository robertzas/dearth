import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../bin/dearth_hub.dart';

void main() {
  test('a second signal during graceful shutdown forces an immediate exit', () async {
    final stop = Completer<void>();
    final exits = <int>[];
    final controller = ShutdownController(onStop: () => stop.future, onExit: exits.add);
    var finished = false;
    unawaited(controller.done.then((_) => finished = true));

    controller.handleSignal(ProcessSignal.sigint);
    expect(controller.stopping, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(exits, isEmpty);
    expect(finished, isFalse);

    controller.handleSignal(ProcessSignal.sigint);
    expect(exits, [130], reason: 'second SIGINT exits 130');
    controller.handleSignal(ProcessSignal.sigterm);
    expect(exits, [130, 143], reason: 'second SIGTERM exits 143');

    stop.complete();
    await controller.done.timeout(const Duration(seconds: 2));
    expect(finished, isTrue);
  });

  test('a stop failure still completes the done future without forcing exit', () async {
    final exits = <int>[];
    final controller = ShutdownController(onStop: () async => throw StateError('boom'), onExit: exits.add);
    controller.handleSignal(ProcessSignal.sigterm);
    await controller.done.timeout(const Duration(seconds: 2));
    expect(exits, isEmpty);
    expect(controller.stopping, isTrue);
  });
}
