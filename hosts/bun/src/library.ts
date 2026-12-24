import { dlopen, JSCallback, type Pointer, read, toArrayBuffer } from "bun:ffi";

import { Reader, Writer } from "./codec.ts";
import { SwiftBridgeError, SwiftCancelledError, SwiftException } from "./errors.ts";
import { SwiftStream } from "./stream.ts";

export type Encode = (writer: Writer) => void;
export type Decode<T> = (reader: Reader) => T;

export interface CallOptions {
  /** Cancels the Swift task. The call ends early only if the Swift code checks for cancellation. */
  signal?: AbortSignal;
}

/** Counters of the Swift side, for leak tests. */
export interface SwiftDebug {
  /** References to Swift objects that hosts hold. */
  readonly objects: number;
  /** Result blocks that hosts did not free yet. */
  readonly blocks: number;
  /** Open sessions. */
  readonly sessions: number;
  /** Asynchronous calls and streams that did not finish. */
  readonly runningCalls: number;
}

type CType = "void" | "bool" | "i8" | "i16" | "i32" | "i64" | "u8" | "u16" | "u32" | "u64" | "f32" | "f64" | "ptr";

export type Signature = readonly [arguments: readonly CType[], result: CType];

export interface LibraryDescription {
  /** The start of the names of the runtime functions, for example `sbg_MyModule__`. */
  prefix: string;
  interfaceHash: bigint;
  functions: Record<string, Signature>;
  readError(index: number, reader: Reader): Error;
}

const runtimeFunctions = {
  interface_hash: [[], "u64"],
  open: [["ptr", "i64", "ptr", "ptr"], "ptr"],
  close: [["ptr"], "void"],
  drain: [["ptr"], "ptr"],
  cancel: [["ptr", "i64"], "void"],
  credit: [["ptr", "i64", "i64"], "void"],
  reply: [["ptr", "i64", "ptr", "i64"], "void"],
  alloc: [["i64"], "ptr"],
  free: [["ptr"], "void"],
  retain: [["ptr"], "void"],
  release: [["ptr"], "void"],
  debug_count: [["i32"], "i64"],
} as const satisfies Record<string, Signature>;

// The types of the arguments are checked by the generated code.
// biome-ignore lint/suspicious/noExplicitAny: native functions
type NativeFunction = (...args: any[]) => any;

const blockHeader = 8;

const Status = { value: 0, exportedError: 1, otherError: 2, cancelled: 3, bridgeError: 4 } as const;
const Event = { result: 0, streamItem: 1, callbackEvent: 2, callbackRequest: 3, callbackRelease: 4 } as const;

interface Call {
  onResult(reader: Reader): void;
  onItem?(reader: Reader): void;
}

type Callback =
  | { style: "event"; run(reader: Reader): void }
  | { style: "request"; run(reader: Reader): Promise<Encode> }
  | { style: "synchronous"; run(reader: Reader): Encode };

/**
 * The connection between this JavaScript context and one Swift library.
 *
 * Swift puts events in a queue and calls one thread-safe `JSCallback`. It has no data: it only makes the event loop
 * drain the queue. So a lost order or many calls at once cannot damage anything.
 */
export class Library {
  /** The exported functions, by C name. */
  readonly functions: Record<string, NativeFunction>;
  private readonly runtime: Record<keyof typeof runtimeFunctions, NativeFunction>;
  private readonly signal: JSCallback;
  private readonly syncCallback: JSCallback;
  private session: Pointer | null;

  private lastId = 0;
  private readonly calls = new Map<number, Call>();
  private readonly callbacks = new Map<number, Callback>();
  private keepAlive: ReturnType<typeof setInterval> | null = null;

  constructor(
    path: string,
    private readonly description: LibraryDescription,
  ) {
    const names = Object.entries(runtimeFunctions).map(([name, type]) => [description.prefix + name, type] as const);
    const symbols = dlopen(
      path,
      Object.fromEntries(
        [...names, ...Object.entries(description.functions)].map(([name, [args, returns]]) => [
          name,
          { args: [...args], returns },
        ]),
      ),
    ).symbols as unknown as Record<string, NativeFunction>;
    this.functions = symbols;
    this.runtime = Object.fromEntries(
      Object.keys(runtimeFunctions).map((name) => [name, symbols[description.prefix + name]]),
    ) as typeof this.runtime;

    if (this.runtime.interface_hash() !== description.interfaceHash) {
      throw new SwiftBridgeError(
        "the TypeScript bindings and the Swift library are from different versions; run swift-bridgegen again and rebuild",
      );
    }
    this.signal = new JSCallback(() => this.drain(), { args: ["i64", "ptr"], returns: "void", threadsafe: true });
    this.syncCallback = new JSCallback(
      (id: bigint, bytes: Pointer | null, length: bigint) => this.runSyncCallback(Number(id), bytes, Number(length)),
      { args: ["i64", "ptr", "i64"], returns: "ptr" },
    );
    this.session = this.runtime.open(this.signal.ptr, 0, null, this.syncCallback.ptr) as Pointer;
    // Swift threads must not call JavaScript while the process ends.
    process.once("exit", this.close);
  }

  /** Cancels all calls. Swift does not call JavaScript after this. */
  readonly close = (): void => {
    if (this.session === null) return;
    const session = this.session;
    this.session = null;
    process.off("exit", this.close);
    this.runtime.close(session);
    for (const call of [...this.calls.values()]) call.onResult(cancelledResult());
    this.calls.clear();
    this.callbacks.clear();
    this.updateKeepAlive();
    // A signal that is already in the event loop still uses the callbacks, so free them after it.
    setTimeout(() => {
      this.signal.close();
      this.syncCallback.close();
    }, 100).unref();
  };

  get debug(): SwiftDebug {
    const count = (kind: number) => Number(this.runtime.debug_count(kind));
    return {
      get objects() {
        return count(0);
      },
      get blocks() {
        return count(1);
      },
      get sessions() {
        return count(2);
      },
      get runningCalls() {
        return count(3);
      },
    };
  }

  /** Bun does not wait for promises, so a timer keeps the process alive while Swift works. */
  private updateKeepAlive(): void {
    const isBusy = this.calls.size > 0 || this.callbacks.size > 0;
    if (isBusy && this.keepAlive === null) {
      this.keepAlive = setInterval(() => {}, 0x7fffffff);
    } else if (!isBusy && this.keepAlive !== null) {
      clearInterval(this.keepAlive);
      this.keepAlive = null;
    }
  }

  // Objects

  retain(pointer: number): void {
    this.runtime.retain(pointer);
  }
  release(pointer: number): void {
    this.runtime.release(pointer);
  }

  // Calls

  private openSession(): Pointer {
    if (this.session === null) throw new SwiftBridgeError("the Swift library is closed");
    return this.session;
  }

  /** Gives Swift the encoded arguments. Swift copies them before it returns. */
  private withArguments<T>(
    encode: Encode,
    invoke: (session: Pointer, bytes: Uint8Array | null, length: number) => T,
  ): T {
    const session = this.openSession();
    const writer = new Writer(this);
    try {
      encode(writer);
    } catch (error) {
      writer.discard();
      throw error;
    }
    this.updateKeepAlive();
    const { bytes } = writer;
    return invoke(session, bytes.length > 0 ? bytes : null, bytes.length);
  }

  private takeBlock<T>(block: Pointer, body: (reader: Reader) => T): T {
    try {
      const length = Number(read.u64(block, 0));
      return body(new Reader(length > 0 ? new Uint8Array(toArrayBuffer(block, blockHeader, length)) : new Uint8Array()));
    } finally {
      this.runtime.free(block);
    }
  }

  private readResult<T>(reader: Reader, decode: Decode<T>): T {
    const status = reader.uint8();
    switch (status) {
      case Status.value:
        return decode(reader);
      case Status.exportedError:
        throw this.description.readError(reader.uint32(), reader);
      case Status.otherError:
        throw new SwiftException(reader.string(), reader.string());
      case Status.cancelled:
        throw new SwiftCancelledError();
      case Status.bridgeError:
        throw new SwiftBridgeError(reader.string());
      default:
        return reader.invalidTag("status", status);
    }
  }

  call<T>(
    invoke: (session: Pointer, bytes: Uint8Array | null, length: number) => Pointer,
    encode: Encode,
    decode: Decode<T>,
  ): T {
    return this.takeBlock(this.withArguments(encode, invoke), (reader) => this.readResult(reader, decode));
  }

  /** It is `async`, so that errors in the arguments also reject the promise. */
  async callAsync<T>(
    invoke: (session: Pointer, call: number, bytes: Uint8Array | null, length: number) => void,
    encode: Encode,
    decode: Decode<T>,
    options?: CallOptions,
  ): Promise<T> {
    const abort = options?.signal;
    if (abort?.aborted) throw new SwiftCancelledError();
    const id = ++this.lastId;
    const { promise, resolve, reject } = Promise.withResolvers<T>();
    const cancel = () => this.cancel(id);
    this.calls.set(id, {
      onResult: (reader) => {
        abort?.removeEventListener("abort", cancel);
        try {
          resolve(this.readResult(reader, decode));
        } catch (error) {
          reject(error);
        }
      },
    });
    try {
      this.withArguments(encode, (session, bytes, length) => invoke(session, id, bytes, length));
    } catch (error) {
      this.calls.delete(id);
      this.updateKeepAlive();
      throw error;
    }
    abort?.addEventListener("abort", cancel, { once: true });
    return promise;
  }

  private cancel(id: number): void {
    if (this.session !== null) this.runtime.cancel(this.session, id);
  }

  stream<T>(
    invoke: (session: Pointer, call: number, bytes: Uint8Array | null, length: number) => void,
    encode: Encode,
    decode: Decode<T>,
  ): SwiftStream<T> {
    const id = ++this.lastId;
    const stream = new SwiftStream<T>({
      start: () => {
        this.calls.set(id, {
          onItem: (reader) => {
            // Decode also after a cancel: the element can own object references.
            try {
              stream.push(decode(reader));
            } catch (error) {
              this.cancel(id);
              stream.end({ error });
            }
          },
          onResult: (reader) => {
            try {
              this.readResult(reader, () => {});
              stream.end(null);
            } catch (error) {
              stream.end({ error });
            }
          },
        });
        try {
          this.withArguments(encode, (session, bytes, length) => invoke(session, id, bytes, length));
        } catch (error) {
          this.calls.delete(id);
          this.updateKeepAlive();
          throw error;
        }
      },
      addCredit: (count) => {
        if (this.session !== null) this.runtime.credit(this.session, id, count);
      },
      cancel: () => this.cancel(id),
    });
    return stream;
  }

  // Events

  private drain(): void {
    if (this.session === null) return;
    const block = this.runtime.drain(this.session) as Pointer | null;
    if (!block) return;
    this.takeBlock(block, (events) => {
      while (events.remaining > 0) {
        const kind = events.uint8();
        const id = events.int();
        this.handle(kind, id, events.part(events.uint32()));
      }
    });
    this.updateKeepAlive();
  }

  private handle(kind: number, id: number, payload: Reader): void {
    switch (kind) {
      case Event.result: {
        const call = this.calls.get(id);
        this.calls.delete(id);
        call?.onResult(payload);
        return;
      }
      case Event.streamItem:
        this.calls.get(id)?.onItem?.(payload);
        return;
      case Event.callbackEvent: {
        const callback = this.callbacks.get(id);
        if (callback?.style !== "event") return;
        try {
          callback.run(payload);
        } catch (error) {
          // Like an error in any other event handler. It must not stop the other events.
          queueMicrotask(() => {
            throw error;
          });
        }
        return;
      }
      case Event.callbackRequest: {
        const callback = this.callbacks.get(id);
        if (callback?.style === "request") void this.answer(payload.int(), callback.run(payload));
        return;
      }
      case Event.callbackRelease:
        this.callbacks.delete(id);
        return;
      default:
        payload.invalidTag("event", kind);
    }
  }

  private async answer(request: number, result: Promise<Encode>): Promise<void> {
    let reply: Writer;
    try {
      reply = this.makeReply(await result);
    } catch (error) {
      reply = this.makeErrorReply(error);
    }
    if (this.session === null) return reply.discard();
    this.runtime.reply(this.session, request, reply.bytes, reply.bytes.length);
  }

  private makeReply(encode: Encode): Writer {
    const writer = new Writer(this);
    writer.uint8(0);
    try {
      encode(writer);
      return writer;
    } catch (error) {
      writer.discard();
      return this.makeErrorReply(error);
    }
  }

  private makeErrorReply(error: unknown): Writer {
    const writer = new Writer(this);
    writer.uint8(1);
    writer.string(String(error));
    return writer;
  }

  // Callbacks

  /** For `(…) -> Void`. */
  addEventCallback(run: (reader: Reader) => void): number {
    return this.addCallback({ style: "event", run });
  }

  /** For `(…) async throws -> R`. */
  addRequestCallback(run: (reader: Reader) => Promise<Encode>): number {
    return this.addCallback({ style: "request", run });
  }

  /** For `(…) throws -> R`. */
  addSyncCallback(run: (reader: Reader) => Encode): number {
    return this.addCallback({ style: "synchronous", run });
  }

  private addCallback(callback: Callback): number {
    const id = ++this.lastId;
    this.callbacks.set(id, callback);
    return id;
  }

  removeCallback(id: number): void {
    this.callbacks.delete(id);
  }

  private runSyncCallback(id: number, bytes: Pointer | null, length: number): Pointer {
    let reply: Writer;
    try {
      const callback = this.callbacks.get(id);
      if (callback?.style !== "synchronous") throw new SwiftBridgeError("unknown callback");
      const data = bytes && length > 0 ? new Uint8Array(toArrayBuffer(bytes, 0, length)) : new Uint8Array();
      reply = this.makeReply(callback.run(new Reader(data)));
    } catch (error) {
      reply = this.makeErrorReply(error);
    }
    const block = this.runtime.alloc(reply.bytes.length) as Pointer;
    new Uint8Array(toArrayBuffer(block, blockHeader, reply.bytes.length)).set(reply.bytes);
    return block;
  }
}

function cancelledResult(): Reader {
  return new Reader(new Uint8Array([Status.cancelled]));
}
