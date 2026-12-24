/** An error that Swift threw. Exported error types have a generated subclass with the Swift value. */
export class SwiftException extends Error {
  override name = "SwiftException";
  constructor(
    /** The full name of the Swift type, for example `MyModule.NetworkError`. */
    readonly type: string,
    message: string,
  ) {
    super(message);
  }
}

/** Swift stopped the call with `CancellationError`. The name is the same as for other aborted web APIs. */
export class SwiftCancelledError extends Error {
  override name = "AbortError";
  constructor() {
    super("the Swift call was cancelled");
  }
}

/** The bridge itself failed. For example, the generated files on the two sides are from different versions. */
export class SwiftBridgeError extends Error {
  override name = "SwiftBridgeError";
}
