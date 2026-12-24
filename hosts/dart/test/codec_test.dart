import 'dart:typed_data';

import 'package:swift_bridgegen/generated.dart';
import 'package:test/test.dart';

/// The codec uses the library only for objects and callbacks. This test has none.
class _NoLibrary implements BridgeLibrary {
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _library = _NoLibrary();

Uint8List _write(void Function(BridgeWriter) write) {
  final writer = BridgeWriter(_library);
  write(writer);
  return writer.bytes;
}

BridgeReader _reader(List<int> bytes) =>
    BridgeReader(_library, Uint8List.fromList(bytes));

void main() {
  test('the examples in docs/abi.md', () {
    expect(_write((w) => w.int64(1)), [1, 0, 0, 0, 0, 0, 0, 0]);
    expect(_write((w) => w.uint16(0x1234)), [0x34, 0x12]);
    expect(_write((w) => w.float64(1)), [0, 0, 0, 0, 0, 0, 0xf0, 0x3f]);
    expect(_write((w) => w.string('hé')), [3, 0, 0, 0, 0x68, 0xc3, 0xa9]);
    expect(_write((w) => w.optional(null, w.uint8)), [0]);
    expect(_write((w) => w.optional(9, w.uint8)), [1, 9]);
    expect(_write((w) => w.list([1, 2], w.int16)), [2, 0, 0, 0, 1, 0, 2, 0]);
    expect(_write((w) => w.map({'a': true}, w.string, w.boolean)), [
      1,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0x61,
      1,
    ]);
  });

  test('round trips', () {
    void check<T>(
      List<T> values,
      void Function(BridgeWriter, T) write,
      T Function(BridgeReader) read,
    ) {
      for (final value in values) {
        final reader = _reader(_write((w) => write(w, value)));
        expect(read(reader), value);
        expect(reader.remaining, 0);
      }
    }

    check([-0x80, 0x7f], (w, v) => w.int8(v), (r) => r.int8());
    check([-0x8000, 0x7fff], (w, v) => w.int16(v), (r) => r.int16());
    check([-0x80000000, 0x7fffffff], (w, v) => w.int32(v), (r) => r.int32());
    check([-1 << 63, (1 << 63) - 1], (w, v) => w.int64(v), (r) => r.int64());
    check([0, 0xff], (w, v) => w.uint8(v), (r) => r.uint8());
    check([0, 0xffff], (w, v) => w.uint16(v), (r) => r.uint16());
    check([0, 0xffffffff], (w, v) => w.uint32(v), (r) => r.uint32());
    check([0, (1 << 63) - 1], (w, v) => w.uint(v), (r) => r.uint());
    check(
      [BigInt.zero, (BigInt.one << 64) - BigInt.one],
      (w, v) => w.uint64(v),
      (r) => r.uint64(),
    );
    check([1.5, double.infinity], (w, v) => w.float(v), (r) => r.float());
    check([0.1, 5e-324], (w, v) => w.float64(v), (r) => r.float64());
    check([true, false], (w, v) => w.boolean(v), (r) => r.boolean());
    check(
      ['', 'a\x00b', '👩‍👩‍👧‍👦'],
      (w, v) => w.string(v),
      (r) => r.string(),
    );
    check(
      [
        [
          [1, 2],
          <int>[],
        ],
      ],
      (w, v) => w.list(v, (inner) => w.list(inner, w.int64)),
      (r) => r.list(() => r.list(r.int64)),
    );
    // Larger than the first buffer of the writer.
    check(
      [Uint8List(100000)..fillRange(0, 100000, 7)],
      (w, v) => w.byteList(v),
      (r) => r.byteList(),
    );
  });

  test('numbers that do not fit', () {
    for (final write in <void Function(BridgeWriter)>[
      (w) => w.int8(128),
      (w) => w.int16(-32769),
      (w) => w.int32(1 << 31),
      (w) => w.uint8(-1),
      (w) => w.uint16(1 << 16),
      (w) => w.uint32(1 << 32),
      (w) => w.uint(-1),
      (w) => w.uint64(BigInt.one << 64),
      (w) => w.uint64(-BigInt.one),
    ]) {
      expect(() => _write(write), throwsRangeError);
    }
    expect(
      () => _reader(List.filled(8, 0xff)).complete((r) => r.uint()),
      throwsRangeError,
    );
  });

  test('truncated bytes', () {
    expect(() => _reader([1, 2]).int64(), throwsA(isA<SwiftBridgeException>()));
    expect(
      () => _reader([9, 0, 0, 0, 1]).string(),
      throwsA(isA<SwiftBridgeException>()),
    );
    // A wrong count is an error at once, before any element.
    expect(
      () =>
          _reader([255, 255, 255, 255, 1]).list(() => fail('read an element')),
      throwsA(isA<SwiftBridgeException>()),
    );
  });
}
