import 'dart:async';
import 'dart:typed_data';

import 'bridge_demo.g.dart';

/// One feature of the bridge and the code that proves it.
final class Check {
  const Check(this.name, this.run);
  final String name;
  final Future<void> Function() run;
}

void expect(Object? actual, Object? expected, [String what = '']) {
  if (!_same(actual, expected)) {
    throw StateError(
      '${what.isEmpty ? '' : '$what: '}expected $expected, got $actual',
    );
  }
}

bool _same(Object? a, Object? b) => switch ((a, b)) {
  (final List<Object?> a, final List<Object?> b) =>
    a.length == b.length &&
        Iterable<int>.generate(a.length).every((i) => _same(a[i], b[i])),
  (final Set<Object?> a, final Set<Object?> b) =>
    a.length == b.length && a.containsAll(b),
  (final Map<Object?, Object?> a, final Map<Object?, Object?> b) =>
    a.length == b.length && a.keys.every((key) => _same(a[key], b[key])),
  _ => a == b,
};

Future<E> expectError<E extends Object>(
  FutureOr<Object?> Function() body,
) async {
  try {
    await body();
  } on E catch (error) {
    return error;
  }
  throw StateError('expected an error of type $E');
}

/// Waits for something that Swift does on another thread.
Future<void> eventually(
  FutureOr<bool> Function() condition,
  String what,
) async {
  for (var i = 0; i < 500; i++) {
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('timeout: $what');
}

const _origin = Point(x: 0, y: 0);

Profile _profile() => Profile(
  name: 'Zoë 🧑‍🚀',
  nickname: null,
  home: const Point(x: 1.5, y: -2),
  tags: ['a', '', 'c'],
  scores: {'math': 1.25, 'art': double.infinity},
  favorite: Color.blue,
  shapes: [
    const Shape.group([Shape.empty(), Shape.label('x')]),
  ],
  avatar: Uint8List.fromList([0, 255, 7]),
  lucky: {7, 13},
  matrix: [
    [1, 2],
    [],
    [3],
  ],
  maybePoints: [_origin, null],
);

final List<Check> checks = [
  Check('numbers', () async {
    expect(add(2, 40), 42);
    expect(isEven(-3), false);
    expect(isEven(4), true);
    expect(half(of: 5), 2.5);
    expect(directInt8(-128), -128);
    expect(directUInt32(0xffffffff), 0xffffffff);
    expect(directFloat(0.5), 0.5);
  }),
  Check('number limits', () async {
    final low = Numbers(
      bool_: false,
      int_: -0x8000000000000000,
      int8: -0x80,
      int16: -0x8000,
      int32: -0x80000000,
      int64: -0x8000000000000000,
      uint: 0,
      uint8: 0,
      uint16: 0,
      uint32: 0,
      uint64: BigInt.zero,
      float: -1.5,
      double_: -double.maxFinite,
    );
    final high = Numbers(
      bool_: true,
      int_: 0x7fffffffffffffff,
      int8: 0x7f,
      int16: 0x7fff,
      int32: 0x7fffffff,
      int64: 0x7fffffffffffffff,
      uint: 0x7fffffffffffffff,
      uint8: 0xff,
      uint16: 0xffff,
      uint32: 0xffffffff,
      uint64: BigInt.parse('18446744073709551615'),
      float: double.infinity,
      double_: double.minPositive,
    );
    expect(echoNumbers(low), low);
    expect(echoNumbers(high), high);
    expect(half(of: double.nan).isNaN, true);
    expect(echoInt64(-0x8000000000000000), -0x8000000000000000);
  }),
  Check('integer range errors', () async {
    // The bridge never drops bits without an error.
    await expectError<RangeError>(() => directInt8(128));
    await expectError<RangeError>(() => directUInt32(-1));
    await expectError<RangeError>(() => echoUInt(-1));
    await expectError<RangeError>(maxUInt);
  }),
  Check('strings', () async {
    expect(greet('Dart'), 'Hello, Dart!');
    expect(greet('Zoë 🧑‍🚀\u0000日本'), 'Hello, Zoë 🧑‍🚀\u0000日本!');
    final long = 'é' * 100000;
    expect(greet(long, punctuation: ''), 'Hello, $long');
    expect(greet('', times: 0, punctuation: ''), '');
  }),
  Check('bytes', () async {
    expect(reversed(Uint8List.fromList([1, 2, 255])), [255, 2, 1]);
    expect(reversed(Uint8List(0)), <int>[]);
    final large = Uint8List(1 << 20)..[0] = 9;
    expect(reversed(large).last, 9);
  }),
  Check('arrays', () async {
    expect(sum([1, 2, 3]), 6);
    expect(sum([]), 0);
    expect(sumOfDoubles([0.5, 0.25]), 0.75);
    expect(
      transpose([
        [1, 2, 3],
        [4, 5, 6],
      ]),
      [
        [1.0, 4.0],
        [2.0, 5.0],
        [3.0, 6.0],
      ],
    );
  }),
  Check('dictionaries and sets', () async {
    expect(wordCounts('a b a'), {'a': 2, 'b': 1});
    expect(unique([3, 3, 1]), {1, 3});
  }),
  Check('optionals', () async {
    expect(firstWord('hello world'), 'hello');
    expect(firstWord(''), null);
    expect(firstWord(null), null);
    expect(priorityName(Priority.high), 'high');
    expect(priorityName(null), 'none');
  }),
  Check('default arguments and names', () async {
    expect(greet('x', times: 2), 'Hello, x Hello, x!');
    expect(nextColor(), Color.green);
    expect(nextColor(after: Color.blue), Color.red);
    expect(default_(in_: 5, class_: 3), 2);
  }),
  Check('structs', () async {
    final profile = _profile();
    final copy = echoProfile(profile);
    expect(copy, profile);
    expect(copy.hashCode, profile.hashCode);
    expect(copy.maybePoints, [_origin, null]);
    expect(copy.avatar, [0, 255, 7]);
  }),
  Check('enums', () async {
    expect(Color.blue.rawValue, 'azure');
    expect(Color.green.rawValue, 'green');
    expect(Priority.values.map((p) => p.rawValue).toList(), [1, 2, 10]);
  }),
  Check('enums with payload', () async {
    const shape = Shape.group([
      Shape.circle(center: _origin, radius: 2),
      Shape.scaled(Shape.circle(center: _origin, radius: 1), by: 2),
      Shape.line(_origin, Point(x: 1, y: 1)),
    ]);
    expect(echoShape(shape), shape);
    expect(area(shape), 24.0);
    final text = switch (echoShape(const Shape.label('hi'))) {
      ShapeLabel(:final value) => value,
      _ => 'wrong case',
    };
    expect(text, 'hi');
  }),
  Check('typed errors', () async {
    expect(withdraw(30, from: 100), 70);
    final error = await expectError<BankError>(() => withdraw(5, from: 3));
    expect(error, const BankError.insufficientFunds(needed: 5, available: 3));
    expect(
      await expectError<BankError>(() => withdraw(5, from: -1)),
      const BankError.accountClosed(),
    );
    final validation = await expectError<ValidationError>(
      () => fail(with_: 'validation'),
    );
    expect(validation.reasons, ['empty', 'no @']);
    expect(
      await expectError<PlainError>(() => fail(with_: 'plain')),
      PlainError.second,
    );
  }),
  Check('other errors', () async {
    final error = await expectError<SwiftException>(
      () => fail(with_: 'hidden'),
    );
    expect(error.type, 'BridgeDemo.HiddenError');
    expect(error.message, 'a hidden problem');
    await expectError<SwiftCancelledException>(() => fail(with_: 'cancelled'));
    fail(with_: 'nothing');
  }),
  Check('async results', () async {
    expect(await addLater(1, 2), 3);
    final profile = _profile();
    expect(await echoLater(profile), profile);
  }),
  Check('async errors', () async {
    expect(await failLater(with_: ''), 1);
    await expectError<ValidationError>(() => failLater(with_: 'validation'));
    await expectError<SwiftException>(() => failLater(with_: 'hidden'));
  }),
  Check('async cancel', () async {
    final before = await cancelledWaits();
    final token = CancellationToken();
    final waiting = expectError<SwiftCancelledException>(
      () => waitForever(cancellation: token),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    token.cancel();
    await waiting;
    expect(await cancelledWaits(), before + 1, 'Swift saw the cancel');
    // A token that is already cancelled stops the call before it starts.
    await expectError<SwiftCancelledException>(
      () => waitForever(cancellation: token),
    );
    expect(await cancelledWaits(), before + 1);
  }),
  Check('many concurrent calls', () async {
    final results = await Future.wait([
      for (var i = 0; i < 2000; i++) addLater(i, 1, milliseconds: i % 5),
    ]);
    for (var i = 0; i < results.length; i++) {
      expect(results[i], i + 1);
    }
  }),
  Check('streams', () async {
    expect(await ticks(count: 1000).toList(), List.generate(1000, (i) => i));
    expect(await ticks(count: 0).toList(), <int>[]);
    expect(await shapeStream().toList(), const [
      Shape.empty(),
      Shape.circle(center: Point(x: 1, y: 2), radius: 3),
    ]);
  }),
  Check('stream errors', () async {
    final values = <String>[];
    final error = await expectError<BankError>(
      () => failingStream().forEach(values.add),
    );
    expect(values, ['one', 'two']);
    expect(error, const BankError.accountClosed());
    await expectError<ValidationError>(() => brokenStream().toList());
  }),
  Check('stream cancel', () async {
    final before = await stoppedTickers();
    final values = await ticks(
      count: 1000000,
      milliseconds: 1,
    ).take(3).toList();
    expect(values, [0, 1, 2]);
    await eventually(
      () async => await stoppedTickers() == before + 1,
      'Swift stops the stream',
    );
  }),
  Check('stream backpressure', () async {
    final iterator = StreamIterator(numbersOnDemand());
    expect(await iterator.moveNext(), true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final produced = await producedNumbers();
    if (produced > 40) {
      throw StateError('Swift made $produced values for one that was read');
    }
    for (var i = 0; i < 100; i++) {
      expect(iterator.current, i);
      await iterator.moveNext();
    }
    await iterator.cancel();
  }),
  Check('streams of objects', () async {
    var total = 0;
    await for (final account in accountStream(count: 20)) {
      total += await account.balance;
      account.dispose();
    }
    expect(total, 190);
  }),
  Check('classes', () async {
    final counter = Counter(start: 5);
    expect(counter.increment(), 6);
    expect(counter.increment(by: 4), 10);
    expect(counter.changes, 2);
    counter.value = 1;
    counter.label = 'clicks';
    expect(counter.describe(), 'clicks=1');
    counter.label = null;
    expect(counter.label, null);
    expect(Counter.defaultStep, 5);
    expect(Counter.parsing(text: '12').value, 12);
    await expectError<ValidationError>(() => Counter.parsing(text: 'x'));
  }),
  Check('objects in values', () async {
    final pair = Counter.pair();
    final counter = Counter(start: 10)..merge(pair);
    expect(counter.value, 13);
    final same = counter.itself();
    expect(same, counter, 'the same Swift object');
    same.value = 20;
    expect(counter.value, 20);
    expect(openBox(CounterBox(counter: counter, backup: pair[0])), 21);
    expect(makeBox(4).counter.value, 4);
  }),
  Check('dispose', () async {
    final before = swiftDebug.objects;
    final counter = Counter();
    expect(swiftDebug.objects, before + 1);
    counter.dispose();
    expect(swiftDebug.objects, before);
    counter.dispose();
    expect(swiftDebug.objects, before);
    expect(counter.isDisposed, true);
    await expectError<StateError>(() => counter.value);
    await expectError<StateError>(() => Counter().merge([Counter(), counter]));
  }),
  Check('actors', () async {
    final alice = await makeAccount(owner: 'Alice');
    final bob = Account(owner: 'Bob', balance: 0);
    expect(alice.owner, 'Alice');
    expect(await alice.deposit(10), 110);
    await alice.transfer(60, to: bob);
    expect(await alice.balance, 50);
    expect(await bob.balance, 60);
    await expectError<BankError>(() => alice.transfer(60, to: bob));
    await Future.wait([for (var i = 0; i < 100; i++) bob.deposit(1)]);
    expect(await bob.balance, 160);
    expect((await alice.countdown().toList()).length, 51);
  }),
  Check('synchronous callbacks', () async {
    expect(mapValues([1, 2], using: (v) => 'v$v'), ['v1', 'v2']);
    // The callback can call Swift again.
    expect(mapValues([1], using: (v) => '${add(v, 1)}'), ['2']);
    final error = await expectError<SwiftException>(
      () => mapValues([1], using: (v) => throw const FormatException('no')),
    );
    expect(error.message, 'FormatException: no');
  }),
  Check('event callbacks', () async {
    final steps = <String>[];
    final count = await countWithProgress(
      to: 50,
      onProgress: (value, text) => steps.add('$value $text'),
    );
    expect(count, 50);
    // The events are in the queue before the result.
    expect(steps.length, 50);
    expect(steps.last, '50 step 50');
  }),
  Check('async callbacks', () async {
    expect(await askHost('four', answer: (q) => q.length), 8);
    final late = await askHost(
      'x',
      answer: (q) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return add(20, 1);
      },
    );
    expect(late, 42);
    final error = await expectError<SwiftException>(
      () => askHost('x', answer: (q) async => throw StateError('no answer')),
    );
    expect(error.message.contains('no answer'), true);
  }),
  Check('parallel callbacks', () async {
    final total = await askHostInParallel(
      count: 500,
      answer: (value) async {
        await Future<void>.delayed(Duration(milliseconds: value % 3));
        return value;
      },
    );
    expect(total, 124750);
  }),
  Check('callback lifetime', () async {
    final messages = <String>[];
    final notifier = Notifier();
    await notifier.setListener(messages.add);
    await notifier.notify('one');
    await notifier.notify('two');
    await notifier.removeListener();
    await notifier.notify('three');
    expect(messages, ['one', 'two']);
    notifier.dispose();
  }),
  Check('cancel during a callback', () async {
    final token = CancellationToken();
    final asked = Completer<void>();
    final answer = Completer<int>();
    final call = expectError<SwiftCancelledException>(
      () => askHost(
        'x',
        answer: (q) {
          asked.complete();
          return answer.future;
        },
        cancellation: token,
      ),
    );
    await asked.future;
    token.cancel();
    await call;
    // An answer that comes too late has no effect.
    answer.complete(1);
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }),
  Check('byte order mark', () async {
    expect(greet('\ufeff', punctuation: ''), 'Hello, \ufeff');
    expect(wordCounts('\ufeffa a'), {'\ufeffa': 1, 'a': 1});
    expect(firstWord('\ufeff\ufeffb'), '\ufeff\ufeffb');
  }),
  Check('names of generated code', () async {
    const names = Names(other: 1, value: 'v', tag: [2]);
    expect(echoNames(names), names);
    expect(
      echoNames(names) == const Names(other: 2, value: 'v', tag: [2]),
      false,
    );
    expect(joinNames('a', 'b', r: 'c', result: 'd'), 'abcd');
    expect(callNames(5, (a, b) => a * b), 10);
  }),
  Check('empty structs', () async {
    const nothing = Nothing();
    expect(echoNothing([nothing, nothing, nothing]), [
      nothing,
      nothing,
      nothing,
    ]);
  }),
  Check('numbers that hosts cannot hold', () async {
    final objects = swiftDebug.objects;
    await expectError<RangeError>(unreadableTicket);
    await expectError<RangeError>(() => unreadableTickets().toList());
    await eventually(
      () => swiftDebug.objects <= objects,
      'the objects next to the numbers are free',
    );
  }),
  Check('late answers', () async {
    final objects = swiftDebug.objects;
    expect(await askForAccount(() => Account(owner: 'a', balance: 4)), 4);
    for (var i = 0; i < 10; i++) {
      final token = CancellationToken();
      final answer = Completer<Account>();
      final asked = Completer<void>();
      final call = askForAccount(() {
        asked.complete();
        return answer.future;
      }, cancellation: token);
      await asked.future;
      token.cancel();
      await expectError<SwiftCancelledException>(() => call);
      await eventually(
        () => swiftDebug.pendingRequests == 0,
        'Swift forgets the request',
      );
      final account = Account(owner: 'late', balance: 5);
      answer.complete(account);
      await Future<void>.delayed(const Duration(milliseconds: 1));
      account.dispose();
    }
    await eventually(
      () => swiftDebug.objects <= objects + 1,
      'late objects are free',
    );
  }),
  Check('errors after a cancel', () async {
    await eventually(() => swiftDebug.runningCalls == 0, 'all calls end');
    final objects = swiftDebug.objects;
    await stubbornStream().first;
    await eventually(() => swiftDebug.runningCalls == 0, 'the stream ends');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(
      swiftDebug.objects <= objects,
      true,
      'the object in the error is free',
    );
  }),
  Check('no leaks', () async {
    await eventually(() => swiftDebug.runningCalls == 0, 'all calls end');
    final objects = swiftDebug.objects;
    final blocks = swiftDebug.blocks;
    for (var i = 0; i < 1000; i++) {
      final counter = Counter(start: i);
      final box = CounterBox(counter: counter, backup: counter);
      expect(openBox(box), 2 * i);
      counter.itself().dispose();
      counter.dispose();
      await expectError<BankError>(() => withdraw(1, from: 0));
    }
    // Garbage collection can free older objects at the same time, so the count can also go down.
    if (swiftDebug.objects > objects) {
      throw StateError('${swiftDebug.objects - objects} objects leaked');
    }
    expect(swiftDebug.blocks, blocks, 'blocks');
    expect(swiftDebug.runningCalls, 0, 'calls');
  }),
];
