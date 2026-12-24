/** The C types of functions that have only numbers. `int` is a Swift `Int`: 64 bits, but a `number` in TypeScript. */
export type CType =
  | "void" | "bool" | "int" | "i8" | "i16" | "i32" | "i64" | "u8" | "u16" | "u32" | "f32" | "f64" | "pointer";

/** How to call an exported function. See "Thunks" in docs/abi.md. */
export type FunctionShape =
  | { kind: "direct"; parameters: readonly CType[]; result: CType }
  | { kind: "sync"; isMethod: boolean }
  | { kind: "async"; isMethod: boolean };

export type DirectValue = number | bigint | boolean;

/** What Swift calls. */
export interface HostCallbacks {
  /** Events wait. It runs in the event loop, not on a Swift thread. */
  onSignal(): void;
  /** A synchronous callback. It returns the reply. */
  onCallback(id: number, bytes: Uint8Array): Uint8Array;
}

/**
 * A loaded Swift library with one session. This is the only part that is different for Bun and Node.js.
 *
 * Pointers are numbers: user space addresses have at most 48 bits, so a `number` holds them exactly.
 * The byte arrays that it returns are copies.
 */
export interface NativeLibrary {
  interfaceHash(): bigint;
  open(host: HostCallbacks): void;
  close(): void;
  drain(): Uint8Array | null;
  cancel(call: number): void;
  credit(call: number, count: number): void;
  /** Returns false if Swift did not take the bytes. */
  reply(request: number, bytes: Uint8Array): boolean;
  retain(pointer: number): void;
  release(pointer: number): void;
  debugCount(kind: number): number;
  callDirect(name: string, parameters: readonly DirectValue[]): DirectValue | undefined;
  callSync(name: string, object: number, bytes: Uint8Array): Uint8Array;
  callAsync(name: string, call: number, object: number, bytes: Uint8Array): void;
}

export type Transport = (
  path: string,
  /** The start of the names of the runtime functions, for example `sbg_MyModule__`. */
  prefix: string,
  functions: Readonly<Record<string, FunctionShape>>,
) => NativeLibrary;
