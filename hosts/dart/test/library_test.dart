import 'dart:ffi';
import 'dart:isolate';

import 'package:swift_bridgegen/generated.dart';
import 'package:test/test.dart';

Never _unused() => throw StateError('the library must not call Swift');

/// Bindings and library from different versions.
void _loadWrongVersion(SendPort port) {
  try {
    BridgeLibrary(
      BridgeFunctions(
        interfaceHash: () => 1,
        open: (_, _, _) => _unused(),
        close: nullptr,
        drain: (_) => _unused(),
        cancel: (_, _) => _unused(),
        credit: (_, _, _) => _unused(),
        reply: (_, _, _, _) => _unused(),
        alloc: (_) => _unused(),
        free: (_) => _unused(),
        retain: (_) => _unused(),
        release: nullptr,
        debugCount: (_) => _unused(),
      ),
      interfaceHash: 2,
      readError: (_, _) => _unused(),
    );
  } on SwiftBridgeException {
    port.send('refused');
  }
}

void main() {
  test(
    'a library of another version does not keep the isolate alive',
    () async {
      final messages = ReceivePort();
      final exit = ReceivePort();
      await Isolate.spawn(
        _loadWrongVersion,
        messages.sendPort,
        onExit: exit.sendPort,
      );
      expect(await messages.first, 'refused');
      await exit.first.timeout(const Duration(seconds: 5));
    },
  );
}
