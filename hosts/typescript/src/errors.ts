/** An error that Swift threw. Exported error types have a generated subclass with the Swift value. */
export class SwiftException extends Error {
  override name = "SwiftException";
  /** The full name of the Swift type, for example `MyModule.NetworkError`. */
  readonly type: string;
  constructor(type: string, message: string) {
    super(message);
    this.type = type;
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

/** A short text for a Swift error value. */
export function describe(value: unknown): string {
  return JSON.stringify(value, (_key, part: unknown) => {
    if (typeof part === "bigint") return part.toString();
    if (part instanceof Map || part instanceof Set) return [...part];
    if (part instanceof Uint8Array) return `${part.length} bytes`;
    return part;
  });
}
