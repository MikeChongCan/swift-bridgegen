import { SwiftBridgeError } from "./errors.ts";
import type { Library } from "./library.ts";
import { type ObjectType, SwiftObject } from "./object.ts";

// The format is in docs/abi.md.

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

export function checkInteger(value: number, min: number, max: number, type: string): number {
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new RangeError(`${String(value)} does not fit in ${type}`);
  }
  return value;
}

/** `Int` is a `number` in TypeScript, so it must be an integer that a `number` holds exactly. */
export function checkInt(value: number): number {
  if (!Number.isSafeInteger(value)) {
    throw new RangeError(`${String(value)} is not a safe integer; use Int64 in Swift for a bigint`);
  }
  return value;
}

export function checkInt64(value: bigint): bigint {
  if (typeof value !== "bigint" || BigInt.asIntN(64, value) !== value) {
    throw new RangeError(`${String(value)} does not fit in Int64`);
  }
  return value;
}

export function checkNumber(value: number): number {
  if (typeof value !== "number") throw new TypeError(`expected a number, got ${typeof value}`);
  return value;
}

export function checkBoolean(value: boolean): boolean {
  if (typeof value !== "boolean") throw new TypeError(`expected a boolean, got ${typeof value}`);
  return value;
}

export function toInt(value: bigint | number): number {
  const number = Number(value);
  if (!Number.isSafeInteger(number)) throw unsafeInteger(value);
  return number;
}

function unsafeInteger(value: bigint | number): RangeError {
  return new RangeError(`${value} from Swift is not a safe integer; use Int64 or UInt64 in Swift`);
}

export class Writer {
  private data = new Uint8Array(64);
  private view = new DataView(this.data.buffer);
  private length = 0;
  private readonly retained: number[] = [];
  private readonly callbacks: number[] = [];

  private readonly library: Library;

  constructor(library: Library) {
    this.library = library;
  }

  get bytes(): Uint8Array {
    return this.data.subarray(0, this.length);
  }

  /** Releases what the bytes own. Call it only if Swift will not get them. */
  discard(): void {
    for (const pointer of this.retained) this.library.release(pointer);
    for (const id of this.callbacks) this.library.removeCallback(id);
  }

  /** Makes room and returns the old end. It can replace `view`, so call it before you use `view`. */
  private grow(count: number): number {
    const start = this.length;
    this.length += count;
    if (this.length > this.data.length) {
      const larger = new Uint8Array(Math.max(this.length, this.data.length * 2));
      larger.set(this.data);
      this.data = larger;
      this.view = new DataView(larger.buffer);
    }
    return start;
  }

  bool(value: boolean): void {
    this.uint8(checkBoolean(value) ? 1 : 0);
  }
  int8(value: number): void {
    const at = this.grow(1);
    this.view.setInt8(at, checkInteger(value, -0x80, 0x7f, "Int8"));
  }
  int16(value: number): void {
    const at = this.grow(2);
    this.view.setInt16(at, checkInteger(value, -0x8000, 0x7fff, "Int16"), true);
  }
  int32(value: number): void {
    const at = this.grow(4);
    this.view.setInt32(at, checkInteger(value, -0x80000000, 0x7fffffff, "Int32"), true);
  }
  int64(value: bigint): void {
    const at = this.grow(8);
    this.view.setBigInt64(at, checkInt64(value), true);
  }
  int(value: number): void {
    this.int64(BigInt(checkInt(value)));
  }
  uint8(value: number): void {
    const at = this.grow(1);
    this.view.setUint8(at, checkInteger(value, 0, 0xff, "UInt8"));
  }
  uint16(value: number): void {
    const at = this.grow(2);
    this.view.setUint16(at, checkInteger(value, 0, 0xffff, "UInt16"), true);
  }
  uint32(value: number): void {
    const at = this.grow(4);
    this.view.setUint32(at, checkInteger(value, 0, 0xffffffff, "UInt32"), true);
  }
  uint64(value: bigint): void {
    if (typeof value !== "bigint" || BigInt.asUintN(64, value) !== value) {
      throw new RangeError(`${String(value)} does not fit in UInt64`);
    }
    const at = this.grow(8);
    this.view.setBigUint64(at, value, true);
  }
  uint(value: number): void {
    if (value < 0) throw new RangeError(`${value} does not fit in UInt`);
    this.int(value);
  }
  float(value: number): void {
    const at = this.grow(4);
    this.view.setFloat32(at, checkNumber(value), true);
  }
  double(value: number): void {
    const at = this.grow(8);
    this.view.setFloat64(at, checkNumber(value), true);
  }
  string(value: string): void {
    if (typeof value !== "string") throw new TypeError(`expected a string, got ${typeof value}`);
    this.byteArray(encoder.encode(value));
  }
  byteArray(value: Uint8Array): void {
    if (!(value instanceof Uint8Array)) throw new TypeError("expected a Uint8Array");
    this.uint32(value.length);
    const at = this.grow(value.length);
    this.data.set(value, at);
  }
  optional<T>(value: T | null | undefined, write: (value: T) => void): void {
    const exists = value !== null && value !== undefined;
    this.bool(exists);
    if (exists) write(value);
  }
  array<T>(values: readonly T[], write: (value: T) => void): void {
    this.uint32(values.length);
    for (const value of values) write(value);
  }
  set<T>(values: ReadonlySet<T>, write: (value: T) => void): void {
    this.uint32(values.size);
    for (const value of values) write(value);
  }
  map<K, V>(values: ReadonlyMap<K, V>, writeKey: (key: K) => void, writeValue: (value: V) => void): void {
    this.uint32(values.size);
    for (const [key, value] of values) {
      writeKey(key);
      writeValue(value);
    }
  }
  /** Gives Swift its own strong reference. */
  object<T extends SwiftObject>(value: T, type: ObjectType<T>): void {
    // Swift does not check the class, and two classes can look the same to TypeScript.
    if (!(value instanceof type)) throw new TypeError(`expected an object of the class ${type.name}`);
    const pointer = value.pointerFor(this.library);
    this.library.retain(pointer);
    this.retained.push(pointer);
    this.int64(BigInt(pointer));
  }
  callback(id: number): void {
    this.callbacks.push(id);
    this.int(id);
  }
}

/** Reads values. All of them are copies. Read a complete value with `complete`. */
export class Reader {
  private readonly view: DataView;
  private offset = 0;

  private readonly data: Uint8Array;
  private readonly library: Library;
  private readonly objects: SwiftObject[] = [];
  private failure: RangeError | null = null;

  constructor(library: Library, data: Uint8Array) {
    this.library = library;
    this.data = data;
    this.view = new DataView(data.buffer, data.byteOffset, data.byteLength);
  }

  get remaining(): number {
    return this.data.length - this.offset;
  }

  private take(count: number): number {
    if (count > this.remaining) {
      throw new SwiftBridgeError(`truncated data: need ${count} bytes, have ${this.remaining}`);
    }
    const start = this.offset;
    this.offset += count;
    return start;
  }

  /** A reader for the next `count` bytes. */
  part(count: number): Reader {
    const at = this.take(count);
    return new Reader(this.library, this.data.subarray(at, at + count));
  }

  /**
   * Reads a value to its end, also if a number does not fit. Only then it throws, and releases the objects in the value.
   * An error in the middle would lose the objects after it.
   */
  complete<T>(read: (reader: Reader) => T): T {
    const value = read(this);
    if (this.failure === null) return value;
    this.discard();
    throw this.failure;
  }

  /** Releases the objects of a value that nobody gets. */
  discard(): void {
    for (const object of this.objects) object.dispose();
  }

  private safe(value: bigint): number {
    const number = Number(value);
    if (!Number.isSafeInteger(number)) this.failure ??= unsafeInteger(value);
    return number;
  }

  /** The number of elements of a collection. Every element has at least one byte. */
  private count(): number {
    const count = this.uint32();
    if (count > this.remaining) {
      throw new SwiftBridgeError(`truncated data: ${count} elements in ${this.remaining} bytes`);
    }
    return count;
  }

  bool(): boolean {
    return this.uint8() !== 0;
  }
  int8(): number {
    return this.view.getInt8(this.take(1));
  }
  int16(): number {
    return this.view.getInt16(this.take(2), true);
  }
  int32(): number {
    return this.view.getInt32(this.take(4), true);
  }
  int64(): bigint {
    return this.view.getBigInt64(this.take(8), true);
  }
  int(): number {
    return this.safe(this.int64());
  }
  uint8(): number {
    return this.view.getUint8(this.take(1));
  }
  uint16(): number {
    return this.view.getUint16(this.take(2), true);
  }
  uint32(): number {
    return this.view.getUint32(this.take(4), true);
  }
  uint64(): bigint {
    return this.view.getBigUint64(this.take(8), true);
  }
  uint(): number {
    return this.safe(this.uint64());
  }
  float(): number {
    return this.view.getFloat32(this.take(4), true);
  }
  double(): number {
    return this.view.getFloat64(this.take(8), true);
  }
  string(): string {
    const count = this.uint32();
    const at = this.take(count);
    return decoder.decode(this.data.subarray(at, at + count));
  }
  byteArray(): Uint8Array {
    const count = this.uint32();
    const at = this.take(count);
    return this.data.slice(at, at + count);
  }
  optional<T>(read: () => T): T | null {
    return this.bool() ? read() : null;
  }
  array<T>(read: () => T): T[] {
    const count = this.count();
    const values: T[] = [];
    for (let i = 0; i < count; i++) values.push(read());
    return values;
  }
  set<T>(read: () => T): Set<T> {
    return new Set(this.array(read));
  }
  map<K, V>(readKey: () => K, readValue: () => V): Map<K, V> {
    const count = this.count();
    const values = new Map<K, V>();
    for (let i = 0; i < count; i++) {
      const key = readKey();
      values.set(key, readValue());
    }
    return values;
  }
  /** Takes over one strong reference. */
  object<T extends SwiftObject>(type: ObjectType<T>): T {
    const object = SwiftObject.adopt(type, this.library, this.pointer());
    this.objects.push(object);
    return object;
  }
  pointer(): number {
    return Number(this.uint64());
  }
  invalidTag(type: string, tag: number): never {
    throw new SwiftBridgeError(`invalid tag ${tag} for ${type}`);
  }
}
