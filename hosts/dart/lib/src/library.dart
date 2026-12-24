import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'cancellation.dart';
import 'codec.dart';
import 'errors.dart';
import 'object.dart';

typedef Session = Pointer<Void>;
typedef Bytes = Pointer<Uint8>;

typedef SignalNative = Int8 Function(Int64, Pointer<Void>);
typedef SyncCallbackNative = Bytes Function(Int64, Int64, Bytes, Int64);
typedef OpenNative =
    Session Function(
      Pointer<NativeFunction<SignalNative>>,
      Int64,
      Pointer<NativeFunction<SyncCallbackNative>>,
    );
typedef PointerNative = Void Function(Pointer<Void>);

/// The C functions that every library with generated thunks has.
final class BridgeFunctions {
  const BridgeFunctions({
    required this.interfaceHash,
    required this.open,
    required this.close,
    required this.drain,
    required this.cancel,
    required this.credit,
    required this.reply,
    required this.alloc,
    required this.free,
    required this.retain,
    required this.release,
    required this.debugCount,
  });

  final int Function() interfaceHash;
  final Session Function(
    Pointer<NativeFunction<SignalNative>>,
    int,
    Pointer<NativeFunction<SyncCallbackNative>>,
  )
  open;
  final Pointer<NativeFunction<PointerNative>> close;
  final Bytes Function(Session) drain;
  final void Function(Session, int) cancel;
  final void Function(Session, int, int) credit;
  final bool Function(Session, int, Bytes, int) reply;
  final Bytes Function(int) alloc;
  final void Function(Bytes) free;
  final void Function(Pointer<Void>) retain;
  final Pointer<NativeFunction<PointerNative>> release;
  final int Function(int) debugCount;
}

/// Counters of the Swift side, for leak tests.
final class SwiftDebug {
  const SwiftDebug._(this._count);

  final int Function(int) _count;

  /// References to Swift objects that hosts hold.
  int get objects => _count(0);

  /// Result blocks that hosts did not free yet.
  int get blocks => _count(1);

  /// Open sessions: one for each isolate that uses the library.
  int get sessions => _count(2);

  /// Asynchronous calls and streams that did not finish.
  int get runningCalls => _count(3);

  /// `async` callbacks that Swift waits for.
  int get pendingRequests => _count(4);
}

typedef Encode = void Function(BridgeWriter);
typedef Decode<T> = T Function(BridgeReader);

/// A result status. See `docs/abi.md`.
abstract final class _Status {
  static const value = 0;
  static const exportedError = 1;
  static const otherError = 2;
  static const cancelled = 3;
  static const bridgeError = 4;
}

abstract final class _Event {
  static const result = 0;
  static const streamItem = 1;
  static const callbackEvent = 2;
  static const callbackRequest = 3;
  static const callbackRelease = 4;
}

const _blockHeader = 8;

/// How many stream elements Swift can send before Dart takes them.
const _streamWindow = 16;

/// The connection between this isolate and one Swift library.
///
/// Swift puts events in a queue. It then posts a message to a port of this isolate, and Dart drains the queue.
/// The message goes through `Dart_PostCObject`, which ignores ports that are closed. So it stays safe when the
/// isolate ends while Swift works, for example at a hot restart.
interface class BridgeLibrary implements Finalizable {
  BridgeLibrary(
    this._functions, {
    required int interfaceHash,
    required Object Function(int index, BridgeReader reader) readError,
  }) : _readError = readError {
    if (_functions.interfaceHash() != interfaceHash) {
      throw const SwiftBridgeException(
        'the Dart bindings and the Swift library are from different versions; '
        'run swift-bridgegen again and rebuild',
      );
    }
    _port = RawReceivePort((Object? _) => _drain(), 'swift-bridgegen');
    _port.keepIsolateAlive = false;
    _syncCallback.keepIsolateAlive = false;
    // Swift calls `Dart_PostCObject(port, zeros)`. A null `Dart_CObject` is all zero.
    _session = _functions.open(
      NativeApi.postCObject.cast(),
      _port.sendPort.nativePort,
      _syncCallback.nativeFunction,
    );
    // Runs when the isolate ends: Swift then cancels all calls.
    _closer.attach(this, _session);
  }

  final BridgeFunctions _functions;
  final Object Function(int, BridgeReader) _readError;

  /// It keeps the isolate alive, so it is made only after the check of the version.
  late final RawReceivePort _port;
  late final Session _session;
  late final NativeFinalizer _closer = NativeFinalizer(_functions.close);
  late final NativeFinalizer _releaser = NativeFinalizer(_functions.release);
  late final void Function(Pointer<Void>) _release = _functions.release
      .asFunction();
  late final NativeCallable<SyncCallbackNative> _syncCallback =
      NativeCallable.isolateLocal(_runSyncCallback);

  int _lastId = 0;
  final Map<int, _Call> _calls = {};
  final Map<int, Object> _callbacks = {};

  /// Generated code calls it before a direct call of a C function, because the constructor compares the versions.
  void check() {}

  SwiftDebug get debug => SwiftDebug._(_functions.debugCount);

  void _updateKeepAlive() =>
      _port.keepIsolateAlive = _calls.isNotEmpty || _callbacks.isNotEmpty;

  // Objects

  void retain(Pointer<Void> pointer) => _functions.retain(pointer);
  void release(Pointer<Void> pointer) => _release(pointer);

  void attachObject(SwiftObject object, Pointer<Void> pointer) =>
      _releaser.attach(object, pointer, detach: object);
  void detachObject(SwiftObject object) => _releaser.detach(object);

  // Calls

  /// Gives Swift the encoded arguments. Swift copies them before it returns.
  T _withArguments<T>(Encode encode, T Function(Session, Bytes, int) invoke) {
    final writer = BridgeWriter(this);
    try {
      encode(writer);
      // `invoke` can fail only before the C call, for example because the object is disposed.
      return _withBytes(
        writer,
        (bytes, count) => invoke(_session, bytes, count),
      );
    } catch (_) {
      writer.discard();
      rethrow;
    } finally {
      _updateKeepAlive();
    }
  }

  T _withBytes<T>(BridgeWriter writer, T Function(Bytes, int) body) {
    if (writer.length == 0) return body(nullptr, 0);
    final native = malloc<Uint8>(writer.length);
    try {
      native.asTypedList(writer.length).setAll(0, writer.bytes);
      return body(native, writer.length);
    } finally {
      malloc.free(native);
    }
  }

  T _takeBlock<T>(Bytes block, T Function(BridgeReader) read) {
    try {
      final length = block.cast<Uint64>().value;
      return read(
        BridgeReader(this, (block + _blockHeader).asTypedList(length)),
      );
    } finally {
      _functions.free(block);
    }
  }

  T _readResult<T>(BridgeReader reader, Decode<T> decode) {
    switch (reader.uint8()) {
      case _Status.value:
        return reader.complete(decode);
      case _Status.exportedError:
        throw reader.complete((r) => _readError(r.uint32(), r));
      case _Status.otherError:
        throw SwiftException(reader.string(), reader.string());
      case _Status.cancelled:
        throw const SwiftCancelledException();
      case _Status.bridgeError:
        throw SwiftBridgeException(reader.string());
      case final status:
        reader.invalidTag('status', status);
    }
  }

  T call<T>(
    Bytes Function(Session, Bytes, int) function,
    Encode encode,
    Decode<T> decode,
  ) => _takeBlock(
    _withArguments(encode, function),
    (reader) => _readResult(reader, decode),
  );

  Future<T> callAsync<T>(
    void Function(Session, int, Bytes, int) function,
    Encode encode,
    Decode<T> decode, [
    CancellationToken? cancellation,
  ]) {
    if (cancellation != null && cancellation.isCancelled) {
      return Future.error(const SwiftCancelledException(), StackTrace.current);
    }
    final id = ++_lastId;
    final completer = Completer<T>();
    void cancel() => _functions.cancel(_session, id);
    _calls[id] = _Call(
      onResult: (reader) {
        cancellation?.removeListener(cancel);
        try {
          completer.complete(_readResult(reader, decode));
        } catch (error, stack) {
          completer.completeError(error, stack);
        }
      },
    );
    try {
      _withArguments(encode, (session, bytes, count) {
        function(session, id, bytes, count);
      });
    } catch (error, stack) {
      _calls.remove(id);
      _updateKeepAlive();
      return Future.error(error, stack);
    }
    // It cancels at once if an argument cancelled the token while it was read.
    cancellation?.addListener(cancel);
    return completer.future;
  }

  /// The Swift call starts when somebody listens. Dart then allows Swift to send [_streamWindow] elements, and
  /// allows more only while the listener takes them. So a slow or paused listener stops the Swift loop.
  Stream<T> stream<T>(
    void Function(Session, int, Bytes, int) function,
    Encode encode,
    Decode<T> decode,
  ) {
    final id = ++_lastId;
    late final StreamController<T> controller;
    var isActive = false;
    var taken = 0;

    T countTaken(T value) {
      taken++;
      if (isActive && taken >= _streamWindow ~/ 2) {
        _functions.credit(_session, id, taken);
        taken = 0;
      }
      return value;
    }

    void stop() {
      if (!isActive) return;
      isActive = false;
      _functions.cancel(_session, id);
    }

    controller = StreamController<T>(
      onListen: () {
        _calls[id] = _Call(
          onItem: (reader) {
            // Decode also after a cancel: the element can own object references.
            final T value;
            try {
              value = reader.complete(decode);
            } catch (error, stack) {
              if (isActive) controller.addError(error, stack);
              stop();
              unawaited(controller.close());
              return;
            }
            isActive ? controller.add(value) : reader.discard();
          },
          onResult: (reader) {
            final wasActive = isActive;
            isActive = false;
            // Decode also after a cancel: the error can own object references.
            try {
              _readResult(reader, (_) {});
            } catch (error, stack) {
              wasActive ? controller.addError(error, stack) : reader.discard();
            }
            if (wasActive) unawaited(controller.close());
          },
        );
        try {
          _withArguments(encode, (session, bytes, count) {
            function(session, id, bytes, count);
          });
          isActive = true;
          _functions.credit(_session, id, _streamWindow);
        } catch (error, stack) {
          _calls.remove(id);
          _updateKeepAlive();
          controller.addError(error, stack);
          unawaited(controller.close());
        }
      },
      onCancel: stop,
    );
    // The controller keeps elements while the listener is paused. `map` runs only when the listener gets one.
    return controller.stream.map(countTaken);
  }

  // Events

  void _drain() {
    final block = _functions.drain(_session);
    if (block == nullptr) return;
    _takeBlock(block, (events) {
      while (events.remaining > 0) {
        final kind = events.uint8();
        final id = events.int64();
        final payload = events.part(events.int64());
        switch (kind) {
          case _Event.result:
            _calls.remove(id)?.onResult(payload);
          case _Event.streamItem:
            _calls[id]?.onItem?.call(payload);
          case _Event.callbackEvent:
            (_callbacks[id]! as _EventCallback).handle(payload);
          case _Event.callbackRequest:
            final callback = _callbacks[id]! as _RequestCallback<Object?>;
            // A future does not deliver errors to another error zone, so wait for it in the zone of the callback.
            unawaited(callback.zone.run(() => _answer(callback, payload)));
          case _Event.callbackRelease:
            _callbacks.remove(id);
          default:
            payload.invalidTag('event', kind);
        }
      }
    });
    _updateKeepAlive();
  }

  Future<void> _answer(
    _RequestCallback<Object?> callback,
    BridgeReader payload,
  ) async {
    final request = payload.int64();
    final reply = await _makeReply(() => callback.handle(payload));
    final isTaken = _withBytes(
      reply,
      (bytes, count) => _functions.reply(_session, request, bytes, count),
    );
    // Swift does not wait any more, because the call was cancelled.
    if (!isTaken) reply.discard();
  }

  Future<BridgeWriter> _makeReply(FutureOr<Encode> Function() run) async {
    final writer = BridgeWriter(this);
    try {
      final encode = await run();
      writer.uint8(0);
      encode(writer);
      return writer;
    } catch (error) {
      writer.discard();
      return _errorReply(error);
    }
  }

  BridgeWriter _errorReply(Object error) => BridgeWriter(this)
    ..uint8(1)
    ..string(error.toString());

  // Callbacks

  // `read` decodes the arguments and `run` calls the function of the user.

  /// For `(…) -> Void`. Errors go to the zone of the caller.
  int addEventCallback<A>(Decode<A> read, void Function(A) run) =>
      _addCallback(_EventCallback(Zone.current, read, run));

  /// For `(…) async throws -> R`.
  int addRequestCallback<A>(Decode<A> read, FutureOr<Encode> Function(A) run) =>
      _addCallback(_RequestCallback(Zone.current, read, run));

  /// For `(…) throws -> R`.
  int addSyncCallback<A>(Decode<A> read, Encode Function(A) run) =>
      _addCallback(_SyncCallback(read, run));

  int _addCallback(Object callback) {
    final id = ++_lastId;
    _callbacks[id] = callback;
    return id;
  }

  void removeCallback(int id) => _callbacks.remove(id);

  Bytes _runSyncCallback(int _, int id, Bytes arguments, int length) {
    var writer = BridgeWriter(this);
    try {
      final encode = (_callbacks[id]! as _SyncCallback).handle(
        BridgeReader(
          this,
          length == 0 ? Uint8List(0) : arguments.asTypedList(length),
        ),
      );
      writer.uint8(0);
      encode(writer);
    } catch (error) {
      writer.discard();
      writer = _errorReply(error);
    }
    final block = _functions.alloc(writer.length);
    (block + _blockHeader).asTypedList(writer.length).setAll(0, writer.bytes);
    return block;
  }
}

final class _Call {
  _Call({required this.onResult, this.onItem});
  final void Function(BridgeReader) onResult;
  final void Function(BridgeReader)? onItem;
}

final class _EventCallback<A> {
  _EventCallback(this.zone, this.read, this.run);
  final Zone zone;
  final Decode<A> read;
  final void Function(A) run;
  void handle(BridgeReader reader) =>
      zone.runGuarded(() => run(reader.complete(read)));
}

final class _RequestCallback<A> {
  _RequestCallback(this.zone, this.read, this.run);
  final Zone zone;
  final Decode<A> read;
  final FutureOr<Encode> Function(A) run;
  FutureOr<Encode> handle(BridgeReader reader) => run(reader.complete(read));
}

final class _SyncCallback<A> {
  _SyncCallback(this.read, this.run);
  final Decode<A> read;
  final Encode Function(A) run;
  Encode handle(BridgeReader reader) => run(reader.complete(read));
}
