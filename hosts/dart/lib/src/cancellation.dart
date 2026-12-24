/// Cancels one or more asynchronous Swift calls.
///
/// Cancellation is cooperative, as always in Swift: the call ends early only if the Swift code checks for it.
final class CancellationToken {
  final Set<void Function()> _listeners = {};
  bool _isCancelled = false;

  bool get isCancelled => _isCancelled;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

/// For the runtime only.
extension CancellationListeners on CancellationToken {
  /// Calls [listener] now if the token is already cancelled.
  void addListener(void Function() listener) =>
      _isCancelled ? listener() : _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);
}
