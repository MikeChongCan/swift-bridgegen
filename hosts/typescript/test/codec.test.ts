import assert from "node:assert/strict";
import { test } from "node:test";
import { type Library, Reader, SwiftBridgeError, Writer } from "../dist/generated.js";

// The codec uses the library only for objects and callbacks. This test has none.
const library = null as unknown as Library;

function write(body: (w: Writer) => void): Uint8Array {
  const writer = new Writer(library);
  body(writer);
  return writer.bytes;
}

test("the examples in docs/abi.md", () => {
  const check = (body: (w: Writer) => void, bytes: number[]) => assert.deepEqual([...write(body)], bytes);
  check((w) => w.int(1), [1, 0, 0, 0, 0, 0, 0, 0]);
  check((w) => w.uint16(0x1234), [0x34, 0x12]);
  check((w) => w.double(1), [0, 0, 0, 0, 0, 0, 0xf0, 0x3f]);
  check((w) => w.string("hé"), [3, 0, 0, 0, 0x68, 0xc3, 0xa9]);
  check((w) => w.optional<number>(null, (v) => w.uint8(v)), [0]);
  check((w) => w.optional(9, (v) => w.uint8(v)), [1, 9]);
  check((w) => w.array([1, 2], (v) => w.int16(v)), [2, 0, 0, 0, 1, 0, 2, 0]);
  check(
    (w) => w.map(new Map([["a", true]]), (k) => w.string(k), (v) => w.bool(v)),
    [1, 0, 0, 0, 1, 0, 0, 0, 0x61, 1],
  );
});

test("round trips", () => {
  function check<T>(values: T[], put: (w: Writer, value: T) => void, get: (r: Reader) => T): void {
    for (const value of values) {
      const reader = new Reader(library, write((w) => put(w, value)));
      assert.deepEqual(get(reader), value);
      assert.equal(reader.remaining, 0);
    }
  }
  check([-0x80, 0x7f], (w, v) => w.int8(v), (r) => r.int8());
  check([-0x8000, 0x7fff], (w, v) => w.int16(v), (r) => r.int16());
  check([-0x80000000, 0x7fffffff], (w, v) => w.int32(v), (r) => r.int32());
  check([-(2n ** 63n), 2n ** 63n - 1n], (w, v) => w.int64(v), (r) => r.int64());
  check([Number.MIN_SAFE_INTEGER, Number.MAX_SAFE_INTEGER], (w, v) => w.int(v), (r) => r.int());
  check([0, 0xff], (w, v) => w.uint8(v), (r) => r.uint8());
  check([0, 0xffff], (w, v) => w.uint16(v), (r) => r.uint16());
  check([0, 0xffffffff], (w, v) => w.uint32(v), (r) => r.uint32());
  check([0, Number.MAX_SAFE_INTEGER], (w, v) => w.uint(v), (r) => r.uint());
  check([0n, 2n ** 64n - 1n], (w, v) => w.uint64(v), (r) => r.uint64());
  check([1.5, Infinity, NaN], (w, v) => w.float(v), (r) => r.float());
  check([0.1, 5e-324, NaN], (w, v) => w.double(v), (r) => r.double());
  check([true, false], (w, v) => w.bool(v), (r) => r.bool());
  check(["", "a\0b", "👩‍👩‍👧‍👦", "\ufeffx"], (w, v) => w.string(v), (r) => r.string());
  check(
    [[[1, 2], []]],
    (w, v) => w.array(v, (inner) => w.array(inner, (n) => w.int(n))),
    (r) => r.array(() => r.array(() => r.int())),
  );
  // Larger than the first buffer of the writer.
  check([new Uint8Array(100_000).fill(7)], (w, v) => w.byteArray(v), (r) => r.byteArray());
});

test("numbers that do not fit", () => {
  const cases: ((w: Writer) => void)[] = [
    (w) => w.int8(128),
    (w) => w.int16(-32769),
    (w) => w.int32(2 ** 31),
    (w) => w.uint8(-1),
    (w) => w.uint8(1.5),
    (w) => w.uint32(2 ** 32),
    (w) => w.int(2 ** 53),
    (w) => w.uint(-1),
    (w) => w.int64(2n ** 63n),
    (w) => w.uint64(-1n),
  ];
  for (const body of cases) assert.throws(() => write(body), RangeError);
  assert.throws(() => new Reader(library, new Uint8Array(8).fill(0xff)).complete((r) => r.uint()), RangeError);
});

test("truncated bytes", () => {
  assert.throws(() => new Reader(library, new Uint8Array([1, 2])).int(), SwiftBridgeError);
  assert.throws(() => new Reader(library, new Uint8Array([9, 0, 0, 0, 1])).string(), SwiftBridgeError);
  // A wrong count is an error at once, before any element.
  const huge = () => new Reader(library, new Uint8Array([255, 255, 255, 255, 1]));
  assert.throws(() => huge().array(() => assert.fail("read an element")), SwiftBridgeError);
  assert.throws(() => huge().map(() => assert.fail("read a key"), () => 0), SwiftBridgeError);
});
