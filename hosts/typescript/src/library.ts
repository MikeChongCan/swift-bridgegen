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
  /** `async` callbacks that Swift waits for. */
  readonly pendingRequests: number;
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

/** The `read` functions decode an event. They are separate, so that events can be read without a call. */
interface Call {
  readResult: Decode<unknown>;
  onResult(reader: Reader): void;
  readItem?: Decode<unknown>;
  onItem?(reader: Reader): void;
}

/** `read` decodes the arguments and `run` calls the function of the user, so that arguments can be read without a call. */
type Callback =
  | { style: "event"; read: Decode<unknown>; run(values: unknown): void }
  | { style: "request"; read: Decode<unknown>; run(values: unknown): Promise<Encode> }
  | { style: "synchronous"; read: Decode<unknown>; run(values: unknown): Encode };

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
  private calls = new Map<number, Call>();
  private callbacks = new Map<number, Callback>();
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
    // New maps: if a callback closes the library, `drain` still needs the old ones for the other events of the batch.
    const { calls } = this;
    this.calls = new Map();
    this.callbacks = new Map();
    this.updateKeepAlive();
    for (const call of calls.values()) call.onResult(new Reader(this, new Uint8Array([Status.cancelled])));
  };

  get debug(): SwiftDebug {
    return {
      objects: this.native.debugCount(0),
      blocks: this.native.debugCount(1),
      sessions: this.native.debugCount(2),
      runningCalls: this.native.debugCount(3),
      pendingRequests: this.native.debugCount(4),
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

  /**
   * Encodes the arguments, then calls `invoke` with them and with the address of the object. Swift copies the bytes before
   * `invoke` returns. Encoding can run code of the user, so what it can change is checked after it.
   */
  private withArguments<T>(
    object: SwiftObject | null,
    encode: Encode,
    invoke: (pointer: number, bytes: Uint8Array) => T,
  ): T {
    this.checkOpen();
    const writer = new Writer(this);
    let pointer: number;
    try {
      encode(writer);
      this.checkOpen();
      pointer = object?.pointerFor(this) ?? 0;
    } catch (error) {
      writer.discard();
      throw error;
    }
    const result = invoke(pointer, writer.bytes);
    this.updateKeepAlive();
    return result;
  }

  private checkOpen(): void {
    if (!this.isOpen) throw new SwiftBridgeError("the Swift library is closed");
  }

  private readResult<T>(reader: Reader, decode: Decode<T>): T {
    const status = reader.uint8();
    switch (status) {
      case Status.value:
        return reader.complete(decode);
      case Status.exportedError:
        throw reader.complete((r) => this.description.readError(r.uint32(), r));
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
  callDirect(name: string, object: SwiftObject | null, ...parameters: DirectValue[]): DirectValue | undefined {
    // JavaScript evaluated the parameters before this, so they cannot dispose the object any more.
    if (object) parameters.unshift(object.pointerFor(this));
    return this.native.callDirect(name, parameters);
  }

  call<T>(name: string, object: SwiftObject | null, encode: Encode, decode: Decode<T>): T {
    const result = this.withArguments(object, encode, (pointer, bytes) => this.native.callSync(name, pointer, bytes));
    return this.readResult(new Reader(this, result), decode);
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
    this.start(name, id, object, encode, {
      readResult: decode,
      onResult: (reader) => {
        abort?.removeEventListener("abort", cancel);
        try {
          resolve(this.readResult(reader, decode));
        } catch (error) {
          reject(error);
        }
      },
    });
    abort?.addEventListener("abort", cancel, { once: true });
    // An argument can cancel the call while it is read. The listener does not hear that.
    if (abort?.aborted) cancel();
    return promise;
  }

  /** Events come only in the event loop, so the call is registered in time. */
  private start(name: string, id: number, object: SwiftObject | null, encode: Encode, call: Call): void {
    this.withArguments(object, encode, (pointer, bytes) => {
      this.native.callAsync(name, id, pointer, bytes);
      this.calls.set(id, call);
    });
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
        this.start(name, id, object, encode, {
          readItem: decode,
          onItem: (reader) => {
            // Decode also after a cancel: the element can own object references.
            try {
              const value = reader.complete(decode);
              if (!stream.push(value)) reader.discard();
            } catch (error) {
              this.cancel(id);
              stream.end({ error });
            }
          },
          readResult: () => {},
          onResult: (reader) => {
            try {
              this.readResult(reader, () => {});
              stream.end(null);
            } catch (error) {
              if (!stream.end({ error })) reader.discard();
            }
          },
        });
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
    const events = new Reader(this, bytes);
    const { calls, callbacks } = this;
    while (events.remaining > 0) {
      const kind = events.uint8();
      const id = events.int();
      const payload = events.part(events.int());
      if (this.isOpen) this.handle(kind, id, payload);
      else this.discard(kind, payload, calls.get(id), callbacks.get(id));
    }
    if (this.isOpen) this.updateKeepAlive();
  }

  /** For events that came together with the one that closed the library: only releases the objects in it. */
  private discard(kind: number, payload: Reader, call?: Call, callback?: Callback): void {
    try {
      if (kind === Event.result && call) this.readResult(payload, call.readResult);
      if (kind === Event.streamItem) call?.readItem?.(payload);
      if (kind === Event.callbackRequest) payload.int();
      if (kind === Event.callbackEvent || kind === Event.callbackRequest) callback?.read(payload);
    } catch {
      // The call already ended as cancelled, so nobody gets the error.
    }
    payload.discard();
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
          callback.run(payload.complete(callback.read));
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
        if (callback?.style !== "request") return;
        const request = payload.int();
        try {
          void this.answer(request, callback.run(payload.complete(callback.read)));
        } catch (error) {
          void this.answer(request, Promise.reject(error));
        }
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
    // Swift does not take the reply if the call was cancelled in the meantime.
    if (!this.isOpen || !this.native.reply(request, reply.bytes)) reply.discard();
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
  addEventCallback<T>(read: Decode<T>, run: (values: T) => void): number {
    return this.addCallback({ style: "event", read, run: run as (values: unknown) => void });
  }

  /** For `(…) async throws -> R`. */
  addRequestCallback<T>(read: Decode<T>, run: (values: T) => Promise<Encode>): number {
    return this.addCallback({ style: "request", read, run: run as (values: unknown) => Promise<Encode> });
  }

  /** For `(…) throws -> R`. */
  addSyncCallback<T>(read: Decode<T>, run: (values: T) => Encode): number {
    return this.addCallback({ style: "synchronous", read, run: run as (values: unknown) => Encode });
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
      return this.makeReply(callback.run(new Reader(this, bytes).complete(callback.read))).bytes;
    } catch (error) {
      return this.makeErrorReply(error).bytes;
    }
  }
}
