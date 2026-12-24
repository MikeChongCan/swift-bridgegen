import 'dart:async';
import 'dart:isolate';

import 'package:bridge_demo_app/src/bridge_demo.g.dart';
import 'package:bridge_demo_app/src/checks.dart' show eventually;
import 'package:flutter_test/flutter_test.dart';

Future<void> _work(SendPort port) async {
  final account = Account(owner: 'isolate', balance: 3);
  unawaited(waitForever());
  ticks(count: 1000000, milliseconds: 1).listen((_) {});
  numbersOnDemand().listen((_) {}).pause();
  await account.deposit(1);
  port.send('ready');
  await Completer<void>().future;
}

void main() {
  test('sync and async calls work in another isolate', () async {
    expect(await Isolate.run(() => add(1, 2)), 3);
    expect(await Isolate.run(() => addLater(1, 2)), 3);
  });

  test(
    'the end of an isolate cancels its calls and frees its objects',
    () async {
      add(1, 1);
      await addLater(1, 1);
      await eventually(
        () => swiftDebug.sessions == 1,
        'earlier isolates are closed',
      );
      final objects = swiftDebug.objects;
      final ready = ReceivePort();
      final exit = ReceivePort();
      final isolate = await Isolate.spawn(
        _work,
        ready.sendPort,
        onExit: exit.sendPort,
      );
      await ready.first;
      expect(swiftDebug.sessions, 2);
      expect(swiftDebug.runningCalls, greaterThanOrEqualTo(3));
      isolate.kill(priority: Isolate.immediate);
      await exit.first;
      await eventually(() => swiftDebug.sessions == 1, 'the session closes');
      await eventually(() => swiftDebug.runningCalls == 0, 'the calls end');
      await eventually(
        () => swiftDebug.objects == objects,
        'the objects are free',
      );
    },
  );

  test('garbage collection releases Swift objects', () async {
    final before = swiftDebug.objects;
    void create() {
      for (var i = 0; i < 10000; i++) {
        Counter(start: i);
      }
    }

    create();
    final waste = <List<int>>[];
    await eventually(() {
      // New memory makes the garbage collector run.
      for (var i = 0; i < 200; i++) {
        waste.add(List.filled(20000, i));
      }
      waste.clear();
      return swiftDebug.objects < before + 5000;
    }, 'the finalizers run');
  });
}
