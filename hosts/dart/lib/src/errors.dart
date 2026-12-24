/// A Swift error of a type that is not exported.
final class SwiftException implements Exception {
  const SwiftException(this.type, this.message);

  /// The full name of the Swift type, for example `MyModule.NetworkError`.
  final String type;

  /// `String(describing:)` of the Swift error.
  final String message;

  @override
  String toString() => 'SwiftException($type): $message';
}

/// Swift stopped the call with `CancellationError`.
final class SwiftCancelledException implements Exception {
  const SwiftCancelledException();

  @override
  String toString() => 'SwiftCancelledException';
}

/// The bridge itself failed. For example, the generated files on the two sides are from different versions.
final class SwiftBridgeException implements Exception {
  const SwiftBridgeException(this.message);

  final String message;

  @override
  String toString() => 'SwiftBridgeException: $message';
}
