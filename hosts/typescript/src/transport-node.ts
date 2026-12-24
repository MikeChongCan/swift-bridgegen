import { createRequire } from "node:module";
import { resolve } from "node:path";
import type { DirectValue, FunctionShape, HostCallbacks, NativeLibrary, Transport } from "./transport.ts";

/** An opaque value of the addon. */
type Handle = { readonly handle: unique symbol };

/** The functions of native/addon.c. */
interface Addon {
  load(path: string, prefix: string): Handle;
  bindDirect(library: Handle, name: string, parameters: string, result: string): (...values: DirectValue[]) => DirectValue;
  bindSync(library: Handle, name: string, isMethod: boolean): (object: number, bytes: Uint8Array) => Uint8Array;
  bindAsync(library: Handle, name: string, isMethod: boolean): (call: number, object: number, bytes: Uint8Array) => void;
  interfaceHash(library: Handle): bigint;
  open(library: Handle, onSignal: () => void, onCallback: HostCallbacks["onCallback"]): void;
  close(library: Handle): void;
  drain(library: Handle): Uint8Array | null;
  cancel(library: Handle, call: number): void;
  credit(library: Handle, call: number, count: number): void;
  reply(library: Handle, request: number, bytes: Uint8Array): void;
  retain(library: Handle, pointer: number): void;
  release(library: Handle, pointer: number): void;
  debugCount(library: Handle, kind: number): number;
}

/** One letter for each type. The addon knows the same letters. */
const letters = {
  void: "v", bool: "b", int: "n", i8: "i", i16: "i", i32: "i", i64: "l", u8: "u", u16: "u", u32: "u", f32: "f", f64: "d",
  pointer: "p",
} as const;

let addon: Addon | null = null;

function loadAddon(): Addon {
  addon ??= createRequire(import.meta.url)("../build/Release/swift_bridgegen.node") as Addon;
  return addon;
}

/** Uses a Node-API addon. It works in Node.js and also in Bun. */
export const nodeApiTransport: Transport = (path, prefix, functions): NativeLibrary => {
  const native = loadAddon();
  // Windows looks for other DLLs next to the library only if the path is absolute.
  const library = native.load(resolve(path), prefix);
  const direct = new Map<string, ReturnType<Addon["bindDirect"]>>();
  const sync = new Map<string, ReturnType<Addon["bindSync"]>>();
  const async = new Map<string, ReturnType<Addon["bindAsync"]>>();
  for (const [name, shape] of Object.entries<FunctionShape>(functions)) {
    if (shape.kind === "direct") {
      const parameters = shape.parameters.map((type) => letters[type]).join("");
      direct.set(name, native.bindDirect(library, name, parameters, letters[shape.result]));
    } else if (shape.kind === "sync") {
      sync.set(name, native.bindSync(library, name, shape.isMethod));
    } else {
      async.set(name, native.bindAsync(library, name, shape.isMethod));
    }
  }
  function get<T>(map: Map<string, T>, name: string): T {
    const found = map.get(name);
    if (!found) throw new Error(`no function ${name}`);
    return found;
  }
  return {
    interfaceHash: () => native.interfaceHash(library),
    open: (host) => native.open(library, () => host.onSignal(), (id, bytes) => host.onCallback(id, bytes)),
    close: () => native.close(library),
    drain: () => native.drain(library),
    cancel: (call) => native.cancel(library, call),
    credit: (call, count) => native.credit(library, call, count),
    reply: (request, bytes) => native.reply(library, request, bytes),
    retain: (pointer) => native.retain(library, pointer),
    release: (pointer) => native.release(library, pointer),
    debugCount: (kind) => native.debugCount(library, kind),
    callDirect: (name, parameters) => get(direct, name)(...parameters),
    callSync: (name, object, bytes) => get(sync, name)(object, bytes),
    callAsync: (name, call, object, bytes) => get(async, name)(call, object, bytes),
  };
};

export { nodeApiTransport as defaultTransport };
