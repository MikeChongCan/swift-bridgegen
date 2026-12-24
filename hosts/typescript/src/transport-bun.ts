import { createRequire } from "node:module";
import type * as BunFFI from "bun:ffi";
import type { FFIType, JSCallback, Pointer } from "bun:ffi";
import type { CType, DirectValue, FunctionShape, NativeLibrary, Transport } from "./transport.ts";

// biome-ignore lint/suspicious/noExplicitAny: the C signatures are data
type NativeFunction = (...parameters: any[]) => any;
type Signature = { args: FFIType[]; returns: FFIType };

const blockHeader = 8;

/** Uses `bun:ffi`. Bun calls it experimental, also its thread-safe callbacks. */
export const bunTransport: Transport = (path, prefix, functions): NativeLibrary => {
  // Not an import, because Node.js also loads this file and has no such module.
  const { dlopen, FFIType, JSCallback, read, toArrayBuffer } = createRequire(import.meta.url)("bun:ffi") as typeof BunFFI;
  const { ptr, void: nothing, bool, i8, i16, i32, i64, u8, u16, u32, u64, f32, f64 } = FFIType;

  const types: Record<CType, FFIType> = {
    void: nothing, bool, int: i64, i8, i16, i32, i64, u8, u16, u32, f32, f64, pointer: ptr,
  };

  const runtime = {
    interface_hash: { args: [], returns: u64 },
    open: { args: [ptr, i64, ptr, ptr], returns: ptr },
    close: { args: [ptr], returns: nothing },
    drain: { args: [ptr], returns: ptr },
    cancel: { args: [ptr, i64], returns: nothing },
    credit: { args: [ptr, i64, i64], returns: nothing },
    reply: { args: [ptr, i64, ptr, i64], returns: nothing },
    alloc: { args: [i64], returns: ptr },
    free: { args: [ptr], returns: nothing },
    retain: { args: [ptr], returns: nothing },
    release: { args: [ptr], returns: nothing },
    debug_count: { args: [i32], returns: i64 },
  } satisfies Record<string, Signature>;

  function signature(shape: FunctionShape): Signature {
    if (shape.kind === "direct") {
      return { args: shape.parameters.map((type) => types[type]), returns: types[shape.result] };
    }
    const object = shape.isMethod ? [ptr] : [];
    return shape.kind === "sync"
      ? { args: [ptr, ...object, ptr, i64], returns: ptr }
      : { args: [ptr, i64, ...object, ptr, i64], returns: nothing };
  }

  const names = Object.keys(runtime) as (keyof typeof runtime)[];
  const { symbols } = dlopen(path, {
    ...Object.fromEntries(names.map((name) => [prefix + name, runtime[name]])),
    ...Object.fromEntries(Object.entries(functions).map(([name, shape]) => [name, signature(shape)])),
  }) as unknown as { symbols: Record<string, NativeFunction> };
  const native = Object.fromEntries(names.map((name) => [name, symbols[prefix + name]])) as Record<
    keyof typeof runtime,
    NativeFunction
  >;
  let session: Pointer | null = null;
  let callbacks: JSCallback[] = [];

  function get(name: string): NativeFunction {
    const found = symbols[name];
    if (!found) throw new Error(`no function ${name}`);
    return found;
  }
  // An empty array has no address.
  const address = (bytes: Uint8Array) => (bytes.length > 0 ? bytes : null);

  function takeBlock(block: Pointer): Uint8Array {
    const length = Number(read.u64(block, 0));
    const bytes = length > 0 ? new Uint8Array(toArrayBuffer(block, blockHeader, length)).slice() : new Uint8Array();
    native.free(block);
    return bytes;
  }

  return {
    interfaceHash: () => native.interface_hash(),
    open(host) {
      const signal = new JSCallback(() => host.onSignal(), {
        args: [i64, ptr],
        returns: nothing,
        threadsafe: true,
      });
      const callback = new JSCallback(
        (_message: Pointer, id: bigint, data: Pointer | null, length: bigint) => {
          const count = Number(length);
          const bytes = data && count > 0 ? new Uint8Array(toArrayBuffer(data, 0, count)).slice() : new Uint8Array();
          const reply = host.onCallback(Number(id), bytes);
          const block = native.alloc(reply.length) as Pointer;
          new Uint8Array(toArrayBuffer(block, blockHeader, reply.length)).set(reply);
          return block;
        },
        { args: [ptr, i64, ptr, i64], returns: ptr },
      );
      callbacks = [signal, callback];
      session = native.open(signal.ptr, 0, null, callback.ptr);
    },
    close() {
      native.close(session);
      session = null;
      // A signal that is already in the event loop still uses the callback, so free it later.
      const closing = callbacks;
      setTimeout(() => {
        for (const callback of closing) callback.close();
      }, 100).unref();
    },
    drain() {
      const block = native.drain(session) as Pointer | null;
      return block ? takeBlock(block) : null;
    },
    cancel: (call) => native.cancel(session, call),
    credit: (call, count) => native.credit(session, call, count),
    reply: (request, bytes) => native.reply(session, request, address(bytes), bytes.length),
    retain: (pointer) => native.retain(pointer),
    release: (pointer) => native.release(pointer),
    debugCount: (kind) => Number(native.debug_count(kind)),
    callDirect: (name, parameters): DirectValue | undefined => get(name)(...parameters),
    callSync: (name, object, bytes) =>
      takeBlock(
        object === 0
          ? get(name)(session, address(bytes), bytes.length)
          : get(name)(session, object, address(bytes), bytes.length),
      ),
    callAsync(name, call, object, bytes) {
      if (object === 0) get(name)(session, call, address(bytes), bytes.length);
      else get(name)(session, call, object, address(bytes), bytes.length);
    },
  };
};
