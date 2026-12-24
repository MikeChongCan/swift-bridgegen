import 'dart:ffi';

import 'library.dart';

/// A reference to a Swift object.
///
/// [dispose] releases it now. Without it, a finalizer releases it some time after garbage collection.
abstract base class SwiftObject implements Finalizable {
  SwiftObject(this.library, Pointer<Void> pointer) : _pointer = pointer {
    library.attachObject(this, pointer);
  }

  final BridgeLibrary library;
  Pointer<Void>? _pointer;

  bool get isDisposed => _pointer == null;

  Pointer<Void> get pointer =>
      _pointer ?? (throw StateError('$runtimeType is disposed'));

  void dispose() {
    final pointer = _pointer;
    if (pointer == null) return;
    _pointer = null;
    library.detachObject(this);
    library.release(pointer);
  }

  // Swift can return the same object more than once. Each time Dart gets a new wrapper.

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SwiftObject && _pointer != null && other._pointer == _pointer;

  @override
  late final int hashCode = _pointer.hashCode;
}
