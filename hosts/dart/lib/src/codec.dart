import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'errors.dart';
import 'library.dart';
import 'object.dart';

/// Writes the format in `docs/abi.md`.
final class BridgeWriter {
  BridgeWriter(this._library);

  final BridgeLibrary _library;
  Uint8List _bytes = Uint8List(64);
  late ByteData _data = ByteData.sublistView(_bytes);
  int _length = 0;

  final List<Pointer<Void>> _retained = [];
  final List<int> _callbacks = [];

  int get length => _length;
  Uint8List get bytes => Uint8List.sublistView(_bytes, 0, _length);

  /// Releases what the bytes own. Call it only if Swift will not get them.
  void discard() {
    _retained.forEach(_library.release);
    _callbacks.forEach(_library.removeCallback);
  }

  int _grow(int count) {
    final start = _length;
    _length += count;
    if (_length > _bytes.length) {
      final larger = Uint8List(
        _length > _bytes.length * 2 ? _length : _bytes.length * 2,
      )..setRange(0, start, _bytes);
      _bytes = larger;
      _data = ByteData.sublistView(larger);
    }
    return start;
  }

  // `_grow` can replace `_data`, so it must run before `_data` is read.

  void boolean(bool value) => uint8(value ? 1 : 0);

  void int8(int value) {
    checkRange(value, -0x80, 0x7f, 'Int8');
    final at = _grow(1);
    _data.setInt8(at, value);
  }

  void int16(int value) {
    checkRange(value, -0x8000, 0x7fff, 'Int16');
    final at = _grow(2);
    _data.setInt16(at, value, Endian.little);
  }

  void int32(int value) {
    checkRange(value, -0x80000000, 0x7fffffff, 'Int32');
    final at = _grow(4);
    _data.setInt32(at, value, Endian.little);
  }

  void int64(int value) {
    final at = _grow(8);
    _data.setInt64(at, value, Endian.little);
  }

  void uint8(int value) {
    checkRange(value, 0, 0xff, 'UInt8');
    final at = _grow(1);
    _bytes[at] = value;
  }

  void uint16(int value) {
    checkRange(value, 0, 0xffff, 'UInt16');
    final at = _grow(2);
    _data.setUint16(at, value, Endian.little);
  }

  void uint32(int value) {
    checkRange(value, 0, 0xffffffff, 'UInt32');
    final at = _grow(4);
    _data.setUint32(at, value, Endian.little);
  }

  void uint(int value) {
    if (value < 0) throw RangeError.value(value, null, 'does not fit in UInt');
    int64(value);
  }

  void uint64(BigInt value) {
    if (value.isNegative || value.bitLength > 64) {
      throw RangeError('$value does not fit in UInt64');
    }
    int64(value.toSigned(64).toInt());
  }

  void float(double value) {
    final at = _grow(4);
    _data.setFloat32(at, value, Endian.little);
  }

  void float64(double value) {
    final at = _grow(8);
    _data.setFloat64(at, value, Endian.little);
  }

  void string(String value) => byteList(utf8.encode(value));

  void byteList(Uint8List value) {
    uint32(value.length);
    final at = _grow(value.length);
    _bytes.setRange(at, at + value.length, value);
  }

  void optional<T extends Object>(T? value, void Function(T) write) {
    boolean(value != null);
    if (value != null) write(value);
  }

  void list<T>(Iterable<T> values, void Function(T) write) {
    uint32(values.length);
    values.forEach(write);
  }

  void map<K, V>(
    Map<K, V> values,
    void Function(K) writeKey,
    void Function(V) writeValue,
  ) {
    uint32(values.length);
    values.forEach((key, value) {
      writeKey(key);
      writeValue(value);
    });
  }

  /// Gives Swift its own strong reference.
  void object(SwiftObject value) {
    final pointer = value.pointer;
    _library.retain(pointer);
    _retained.add(pointer);
    int64(pointer.address);
  }

  void callback(int id) {
    _callbacks.add(id);
    int64(id);
  }
}

/// Reads the format in `docs/abi.md`. All values are copies.
final class BridgeReader {
  BridgeReader(this._library, this._bytes)
    : _data = ByteData.sublistView(_bytes);

  final BridgeLibrary _library;
  final Uint8List _bytes;
  final ByteData _data;
  int _offset = 0;
  final List<SwiftObject> _objects = [];
  RangeError? _failure;

  int get remaining => _bytes.length - _offset;

  int _take(int count) {
    if (count > remaining) {
      throw SwiftBridgeException(
        'truncated data: need $count bytes, have $remaining',
      );
    }
    final start = _offset;
    _offset += count;
    return start;
  }

  /// A reader for the next [count] bytes.
  BridgeReader part(int count) {
    final at = _take(count);
    return BridgeReader(
      _library,
      Uint8List.sublistView(_bytes, at, at + count),
    );
  }

  /// Reads a value to its end, also if a number does not fit. Only then it throws, and releases the objects in the
  /// value. An error in the middle would lose the objects after it.
  T complete<T>(T Function(BridgeReader) read) {
    final value = read(this);
    final failure = _failure;
    if (failure == null) return value;
    discard();
    throw failure;
  }

  /// Releases the objects of a value that nobody gets.
  void discard() {
    for (final object in _objects) {
      object.dispose();
    }
  }

  bool boolean() => uint8() != 0;
  int int8() => _data.getInt8(_take(1));
  int int16() => _data.getInt16(_take(2), Endian.little);
  int int32() => _data.getInt32(_take(4), Endian.little);
  int int64() => _data.getInt64(_take(8), Endian.little);
  int uint8() => _bytes[_take(1)];
  int uint16() => _data.getUint16(_take(2), Endian.little);
  int uint32() => _data.getUint32(_take(4), Endian.little);

  int uint() {
    final value = int64();
    if (value < 0) {
      _failure ??= RangeError(
        'a UInt from Swift does not fit in a Dart int; use UInt64 in Swift',
      );
    }
    return value;
  }

  BigInt uint64() => BigInt.from(int64()).toUnsigned(64);
  double float() => _data.getFloat32(_take(4), Endian.little);
  double float64() => _data.getFloat64(_take(8), Endian.little);

  String string() {
    final count = uint32();
    var start = _take(count);
    final end = start + count;
    // The decoder of Dart removes U+FEFF at the start.
    var marks = 0;
    while (end - start >= 3 &&
        _bytes[start] == 0xef &&
        _bytes[start + 1] == 0xbb &&
        _bytes[start + 2] == 0xbf) {
      marks++;
      start += 3;
    }
    final text = utf8.decode(Uint8List.sublistView(_bytes, start, end));
    return marks == 0 ? text : '\ufeff' * marks + text;
  }

  Uint8List byteList() {
    final count = uint32();
    final at = _take(count);
    return _bytes.sublist(at, at + count);
  }

  T? optional<T extends Object>(T Function() read) => boolean() ? read() : null;

  /// The number of elements of a collection. Every element has at least one byte.
  int _count() {
    final count = uint32();
    if (count > remaining) {
      throw SwiftBridgeException(
        'truncated data: $count elements in $remaining bytes',
      );
    }
    return count;
  }

  List<T> list<T>(T Function() read) {
    final count = _count();
    return [for (var i = 0; i < count; i++) read()];
  }

  Set<T> set<T>(T Function() read) => list(read).toSet();

  Map<K, V> map<K, V>(K Function() readKey, V Function() readValue) {
    final count = _count();
    return {for (var i = 0; i < count; i++) readKey(): readValue()};
  }

  /// Takes over one strong reference.
  T object<T extends SwiftObject>(
    T Function(BridgeLibrary, Pointer<Void>) create,
  ) {
    final object = create(_library, Pointer.fromAddress(int64()));
    _objects.add(object);
    return object;
  }

  Never invalidTag(String type, int tag) =>
      throw SwiftBridgeException('invalid tag $tag for $type');
}

int checkRange(int value, int min, int max, String type) {
  if (value < min || value > max) {
    throw RangeError('$value does not fit in $type');
  }
  return value;
}
