import 'dart:async';

import 'package:bridge_demo_app/src/bridge_demo.g.dart';
import 'package:flutter_test/flutter_test.dart';

/// Host code that does strange things while the bridge uses its values.
void main() {
  test('a call that fails releases its arguments', () {
    final disposed = Counter()..dispose();
    final other = Counter();
    final objects = swiftDebug.objects;
    expect(() => disposed.merge([other]), throwsStateError);
    expect(swiftDebug.objects, objects);
    other.dispose();
  });

  test('a listener that pauses gets no more credit', () async {
    final first = Completer<void>();
    late final StreamSubscription<int> subscription;
    subscription = numbersOnDemand().listen((_) {
      subscription.pause();
      if (!first.isCompleted) first.complete();
    });
    await first.future;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // One element was delivered, and Swift can be at most 16 elements ahead.
    expect(await producedNumbers(), lessThanOrEqualTo(17));
    await subscription.cancel();
  });
}
