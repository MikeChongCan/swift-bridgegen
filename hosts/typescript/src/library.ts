import { Reader, Writer } from "./codec.ts";
import { SwiftBridgeError, SwiftCancelledError, SwiftException } from "./errors.ts";
import type { SwiftObject } from "./object.ts";
import { SwiftStream } from "./stream.ts";
import type { DirectValue, FunctionShape, NativeLibrary, Transport } from "./transport.ts";
import { bunTransport } from "./transport-bun.ts";
import { nodeApiTransport } from "./transport-node.ts";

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

export interface LoadOptions {
  /** How to call C functions. The default is `bun:ffi` in Bun and a Node-API addon in Node.js. */
  transport?: Transport;
}

export interface LibraryDescription {
  prefix: string;
  interfaceHash: bigint;
  functions: Readonly<Record<string, FunctionShape>>;
  readError(index: number, reader: Reader): Error;
}

// At run time and not with an export condition: some bundlers for Bun do not know the condition "bun".
const defaultTransport: Transport = "bun" in process.versions ? bunTransport : nodeApiTransport;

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
 * Swift puts events in a queue and signals the event loop. The signal has no data: it only makes the event loop drain
 * the queue. So the order of signals does not matter, and one signal is enough for many events.
 */
export class Library {
  private readonly description: LibraryDescription;
  private readonly native: NativeLibrary;
  private isOpen = true;
  private lastId = 0;
  private readonly calls = new Map<number, Call>();
  private readonly callbacks = new Map<number, Callback>();
  private keepAlive: ReturnType<typeof setInterval> | null = null;

  constructor(path: string, description: LibraryDescription, options: LoadOptions = {}) {
    this.description = description;
    this.native = (options.transport ?? defaultTransport)(path, description.prefix, description.functions);
    if (this.native.interfaceHash() !== description.interfaceHash) {
      throw new SwiftBridgeError(
        "the TypeScript bindings and the Swift library are from different versions; run swift-bridgegen again and rebuild",
      );
    }
    this.native.open({
      onSignal: () => this.drain(),
      onCallback: (id, bytes) => this.runSyncCallback(id, bytes),
    });
    // Swift threads must not call JavaScript while the process ends.
    process.once("exit", this.close);
  }

  /** Cancels all calls. Swift does not call JavaScript after this. */
  readonly close = (): void => {
    if (!this.isOpen) return;
    this.isOpen = false;
    process.off("exit", this.close);
    this.native.close();
    const calls = [...this.calls.values()];
    this.calls.clear();
    this.callbacks.clear();
    this.updateKeepAlive();
    for (const call of calls) call.onResult(new Reader(new Uint8Array([Status.cancelled])));
  };

  get debug(): SwiftDebug {
    return {
      objects: this.native.debugCount(0),
      blocks: this.native.debugCount(1),
      sessions: this.native.debugCount(2),
      runningCalls: this.native.debugCount(3),
    };
  }

  /** The event loop does not wait for promises, so a timer keeps the process alive while Swift works. */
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
    this.native.retain(pointer);
  }
  release(pointer: number): void {
    this.native.release(pointer);
  }

  // Calls

  /** Swift copies the arguments before `invoke` returns. */
  private withArguments<T>(encode: Encode, invoke: (bytes: Uint8Array) => T): T {
    if (!this.isOpen) throw new SwiftBridgeError("the Swift library is closed");
    const writer = new Writer(this);
    try {
      encode(writer);
    } catch (error) {
      writer.discard();
      throw error;
    }
    this.updateKeepAlive();
    return invoke(writer.bytes);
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

  /** For functions that have only numbers. */
  callDirect(name: string, ...parameters: DirectValue[]): DirectValue | undefined {
    return this.native.callDirect(name, parameters);
  }

  call<T>(name: string, object: SwiftObject | null, encode: Encode, decode: Decode<T>): T {
    const result = this.withArguments(encode, (bytes) =>
      this.native.callSync(name, object?.swiftPointer ?? 0, bytes),
    );
    return this.readResult(new Reader(result), decode);
  }

  /** It is `async`, so that errors in the arguments also reject the promise. */
  async callAsync<T>(
    name: string,
    object: SwiftObject | null,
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
      this.withArguments(encode, (bytes) => this.native.callAsync(name, id, object?.swiftPointer ?? 0, bytes));
    } catch (error) {
      this.calls.delete(id);
      this.updateKeepAlive();
      throw error;
    }
    abort?.addEventListener("abort", cancel, { once: true });
    return promise;
  }

  private cancel(id: number): void {
    if (this.isOpen) this.native.cancel(id);
  }

  stream<T>(
    name: string,
    object: SwiftObject | null,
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
          this.withArguments(encode, (bytes) => this.native.callAsync(name, id, object?.swiftPointer ?? 0, bytes));
        } catch (error) {
          this.calls.delete(id);
          this.updateKeepAlive();
          throw error;
        }
      },
      addCredit: (count) => {
        if (this.isOpen) this.native.credit(id, count);
      },
      cancel: () => this.cancel(id),
    });
    return stream;
  }

  // Events

  private drain(): void {
    if (!this.isOpen) return;
    const bytes = this.native.drain();
    if (!bytes) return;
    const events = new Reader(bytes);
    while (events.remaining > 0) {
      const kind = events.uint8();
      const id = events.int();
      this.handle(kind, id, events.part(events.uint32()));
    }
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
    if (this.isOpen) this.native.reply(request, reply.bytes);
    else reply.discard();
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

  private runSyncCallback(id: number, bytes: Uint8Array): Uint8Array {
    try {
      const callback = this.callbacks.get(id);
      if (callback?.style !== "synchronous") throw new SwiftBridgeError("unknown callback");
      return this.makeReply(callback.run(new Reader(bytes))).bytes;
    } catch (error) {
      return this.makeErrorReply(error).bytes;
    }
  }
}
