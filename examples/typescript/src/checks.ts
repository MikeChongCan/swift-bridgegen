import { setTimeout as sleep } from "node:timers/promises";
import { inspect, isDeepStrictEqual } from "node:util";
import {
  Account,
  accountStream,
  add,
  addLater,
  area,
  askHost,
  askForAccount,
  askHostInParallel,
  BankErrorException,
  brokenStream,
  Color,
  ColorRawValue,
  Counter,
  callNames,
  cancelledWaits,
  countWithProgress,
  default_,
  directFloat,
  directInt8,
  directUInt32,
  echoInt,
  echoInt64,
  echoLater,
  echoNames,
  echoNothing,
  echoNumbers,
  echoProfile,
  echoShape,
  echoUInt,
  fail,
  failingStream,
  failLater,
  firstWord,
  greet,
  half,
  isEven,
  joinNames,
  makeAccount,
  makeBox,
  mapValues,
  maxUInt,
  Notifier,
  type Numbers,
  nextColor,
  numbersOnDemand,
  openBox,
  PlainErrorException,
  type Point,
  PriorityRawValue,
  type Profile,
  priorityName,
  producedNumbers,
  reversed,
  Shape,
  SwiftCancelledError,
  SwiftException,
  shapeStream,
  stoppedTickers,
  stubbornStream,
  sum,
  sumOfDoubles,
  swiftDebug,
  ticks,
  transpose,
  unique,
  unreadableTicket,
  unreadableTickets,
  ValidationErrorException,
  waitForever,
  withdraw,
  wordCounts,
} from "./bridge-demo.g.ts";

/** One feature of the bridge and the code that proves it. The names are in examples/features.json. */
export interface Check {
  name: string;
  run(): void | Promise<void>;
}

export function expect(actual: unknown, expected: unknown, what = ""): void {
  if (!isDeepStrictEqual(actual, expected)) {
    throw new Error(`${what && `${what}: `}expected ${inspect(expected)}, got ${inspect(actual)}`);
  }
}

// biome-ignore lint/suspicious/noExplicitAny: any error class
async function expectError<E>(type: abstract new (...args: any[]) => E, body: () => unknown): Promise<E> {
  try {
    await body();
  } catch (error) {
    if (error instanceof type) return error;
    throw error;
  }
  throw new Error(`expected a ${type.name}`);
}

/** Waits for something that Swift does on another thread. */
export async function eventually(condition: () => boolean | Promise<boolean>, what: string): Promise<void> {
  for (let i = 0; i < 500; i++) {
    if (await condition()) return;
    await sleep(10);
  }
  throw new Error(`timeout: ${what}`);
}

async function collect<T>(stream: AsyncIterable<T>): Promise<T[]> {
  const values: T[] = [];
  for await (const value of stream) values.push(value);
  return values;
}

const origin: Point = { x: 0, y: 0 };

export const profile: Profile = {
  name: "Zoë 🧑‍🚀",
  nickname: null,
  home: { x: 1.5, y: -2 },
  tags: ["a", "", "c"],
  scores: new Map([
    ["math", 1.25],
    ["art", Number.POSITIVE_INFINITY],
  ]),
  favorite: Color.blue,
  shapes: [Shape.group([Shape.empty, Shape.label("x")])],
  avatar: new Uint8Array([0, 255, 7]),
  lucky: new Set([7, 13]),
  matrix: [[1, 2], [], [3]],
  maybePoints: [origin, null],
};

export const checks: Check[] = [
  {
    name: "numbers",
    run() {
      expect(add(2, 40), 42);
      expect(isEven(-3), false);
      expect(isEven(4), true);
      expect(half({ of: 5 }), 2.5);
      expect(directInt8(-128), -128);
      expect(directUInt32(0xffffffff), 0xffffffff);
      expect(directFloat(0.5), 0.5);
    },
  },
  {
    name: "number limits",
    run() {
      const low: Numbers = {
        bool: false,
        int: Number.MIN_SAFE_INTEGER,
        int8: -0x80,
        int16: -0x8000,
        int32: -0x80000000,
        int64: -0x8000000000000000n,
        uint: 0,
        uint8: 0,
        uint16: 0,
        uint32: 0,
        uint64: 0n,
        float: -1.5,
        double: -Number.MAX_VALUE,
      };
      const high: Numbers = {
        bool: true,
        int: Number.MAX_SAFE_INTEGER,
        int8: 0x7f,
        int16: 0x7fff,
        int32: 0x7fffffff,
        int64: 0x7fffffffffffffffn,
        uint: Number.MAX_SAFE_INTEGER,
        uint8: 0xff,
        uint16: 0xffff,
        uint32: 0xffffffff,
        uint64: 0xffffffffffffffffn,
        float: Number.POSITIVE_INFINITY,
        double: Number.MIN_VALUE,
      };
      expect(echoNumbers(low), low);
      expect(echoNumbers(high), high);
      expect(half({ of: Number.NaN }), Number.NaN);
      expect(echoInt64(-0x8000000000000000n), -0x8000000000000000n);
      expect(echoInt(Number.MIN_SAFE_INTEGER), Number.MIN_SAFE_INTEGER);
    },
  },
  {
    name: "integer range errors",
    async run() {
      // The bridge never drops bits without an error.
      await expectError(RangeError, () => directInt8(128));
      await expectError(RangeError, () => directUInt32(-1));
      await expectError(RangeError, () => echoUInt(-1));
      await expectError(RangeError, maxUInt);
      await expectError(RangeError, () => echoInt(1.5));
      await expectError(RangeError, () => echoInt(2 ** 53));
      await expectError(RangeError, () => add(Number.MAX_SAFE_INTEGER, 1));
      await expectError(RangeError, () => echoInt64(2n ** 63n));
    },
  },
  {
    name: "strings",
    run() {
      expect(greet("Script"), "Hello, Script!");
      expect(greet("Zoë 🧑‍🚀\u0000日本"), "Hello, Zoë 🧑‍🚀\u0000日本!");
      const long = "é".repeat(100000);
      expect(greet(long, { punctuation: "" }), `Hello, ${long}`);
      expect(greet("", { times: 0, punctuation: "" }), "");
    },
  },
  {
    name: "bytes",
    run() {
      expect(reversed(new Uint8Array([1, 2, 255])), new Uint8Array([255, 2, 1]));
      expect(reversed(new Uint8Array()), new Uint8Array());
      const large = new Uint8Array(1 << 20);
      large[0] = 9;
      expect(reversed(large).at(-1), 9);
    },
  },
  {
    name: "arrays",
    run() {
      expect(sum([1, 2, 3]), 6);
      expect(sum([]), 0);
      expect(sumOfDoubles([0.5, 0.25]), 0.75);
      expect(
        transpose([
          [1, 2, 3],
          [4, 5, 6],
        ]),
        [
          [1, 4],
          [2, 5],
          [3, 6],
        ],
      );
    },
  },
  {
    name: "dictionaries and sets",
    run() {
      const counts = wordCounts("a b a");
      expect([counts.size, counts.get("a"), counts.get("b")], [2, 2, 1]);
      expect(unique([3, 3, 1]), new Set([1, 3]));
    },
  },
  {
    name: "optionals",
    run() {
      expect(firstWord("hello world"), "hello");
      expect(firstWord(""), null);
      expect(firstWord(null), null);
      expect(priorityName("high"), "high");
      expect(priorityName(null), "none");
    },
  },
  {
    name: "default arguments and names",
    run() {
      expect(greet("x", { times: 2 }), "Hello, x Hello, x!");
      expect(nextColor(), "green");
      expect(nextColor({ after: "blue" }), "red");
      expect(default_({ in: 5, class: 3 }), 2);
    },
  },
  {
    name: "structs",
    run() {
      expect(echoProfile(profile), profile);
    },
  },
  {
    name: "enums",
    async run() {
      expect(ColorRawValue.blue, "azure");
      expect(ColorRawValue[Color.green], "green");
      expect(Object.values(PriorityRawValue), [1, 2, 10]);
      await expectError(TypeError, () => nextColor({ after: "pink" as Color }));
    },
  },
  {
    name: "enums with payload",
    run() {
      const shape = Shape.group([
        Shape.circle({ center: origin, radius: 2 }),
        Shape.scaled(Shape.circle({ center: origin, radius: 1 }), { by: 2 }),
        Shape.line(origin, { x: 1, y: 1 }),
      ]);
      expect(echoShape(shape), shape);
      expect(area(shape), 24);
      const label = echoShape({ kind: "label", value: "hi" });
      expect(label.kind === "label" && label.value, "hi");
    },
  },
  {
    name: "typed errors",
    async run() {
      expect(withdraw(30, { from: 100 }), 70);
      const error = await expectError(BankErrorException, () => withdraw(5, { from: 3 }));
      expect(error.value, { kind: "insufficientFunds", needed: 5, available: 3 });
      const closed = await expectError(BankErrorException, () => withdraw(5, { from: -1 }));
      expect(closed.value.kind, "accountClosed");
      const validation = await expectError(ValidationErrorException, () => fail({ with: "validation" }));
      expect(validation.value, { field: "email", reasons: ["empty", "no @"] });
      expect((await expectError(PlainErrorException, () => fail({ with: "plain" }))).value, "second");
    },
  },
  {
    name: "other errors",
    async run() {
      const error = await expectError(SwiftException, () => fail({ with: "hidden" }));
      expect(error.type, "BridgeDemo.HiddenError");
      expect(error.message, "a hidden problem");
      await expectError(SwiftCancelledError, () => fail({ with: "cancelled" }));
      fail({ with: "nothing" });
    },
  },
  {
    name: "async results",
    async run() {
      expect(await addLater(1, 2), 3);
      expect(await echoLater(profile), profile);
    },
  },
  {
    name: "async errors",
    async run() {
      expect(await failLater({ with: "" }), 1);
      await expectError(ValidationErrorException, () => failLater({ with: "validation" }));
      await expectError(SwiftException, () => failLater({ with: "hidden" }));
    },
  },
  {
    name: "async cancel",
    async run() {
      const before = await cancelledWaits();
      const controller = new AbortController();
      const waiting = expectError(SwiftCancelledError, () => waitForever({ signal: controller.signal }));
      await sleep(20);
      controller.abort();
      await waiting;
      expect(await cancelledWaits(), before + 1, "Swift saw the cancel");
      // A signal that is already aborted stops the call before it starts.
      await expectError(SwiftCancelledError, () => waitForever({ signal: controller.signal }));
      expect(await cancelledWaits(), before + 1);
    },
  },
  {
    name: "many concurrent calls",
    async run() {
      const results = await Promise.all(
        Array.from({ length: 2000 }, (_, i) => addLater(i, 1, { milliseconds: i % 5 })),
      );
      results.forEach((result, i) => {
        expect(result, i + 1);
      });
    },
  },
  {
    name: "streams",
    async run() {
      expect(
        await collect(ticks({ count: 1000 })),
        Array.from({ length: 1000 }, (_, i) => i),
      );
      expect(await collect(ticks({ count: 0 })), []);
      expect(await collect(shapeStream()), [Shape.empty, Shape.circle({ center: { x: 1, y: 2 }, radius: 3 })]);
    },
  },
  {
    name: "stream errors",
    async run() {
      const values: string[] = [];
      const error = await expectError(BankErrorException, async () => {
        for await (const value of failingStream()) values.push(value);
      });
      expect(values, ["one", "two"]);
      expect(error.value.kind, "accountClosed");
      await expectError(ValidationErrorException, () => collect(brokenStream()));
    },
  },
  {
    name: "stream cancel",
    async run() {
      const before = await stoppedTickers();
      const values: number[] = [];
      for await (const value of ticks({ count: 1000000, milliseconds: 1 })) {
        values.push(value);
        if (values.length === 3) break;
      }
      expect(values, [0, 1, 2]);
      await eventually(async () => (await stoppedTickers()) === before + 1, "Swift stops the stream");
    },
  },
  {
    name: "stream backpressure",
    async run() {
      const stream = numbersOnDemand();
      expect(await stream.next(), { value: 0, done: false });
      await sleep(100);
      const produced = await producedNumbers();
      if (produced > 40) throw new Error(`Swift made ${produced} values for one that was read`);
      for (let i = 1; i < 100; i++) expect((await stream.next()).value, i);
      await stream.return();
      expect((await stream.next()).done, true);
    },
  },
  {
    name: "streams of objects",
    async run() {
      let total = 0;
      for await (const account of accountStream({ count: 20 })) {
        total += await account.balance;
        account.dispose();
      }
      expect(total, 190);
    },
  },
  {
    name: "classes",
    async run() {
      const counter = new Counter({ start: 5 });
      expect(counter.increment(), 6);
      expect(counter.increment({ by: 4 }), 10);
      expect(counter.changes, 2);
      counter.value = 1;
      counter.label = "clicks";
      expect(counter.describe(), "clicks=1");
      counter.label = null;
      expect(counter.label, null);
      expect(Counter.defaultStep, 5);
      const parsed = Counter.parsing({ text: "12" });
      expect(parsed.value, 12);
      expect(parsed instanceof Counter, true);
      await expectError(ValidationErrorException, () => Counter.parsing({ text: "x" }));
    },
  },
  {
    name: "objects in values",
    run() {
      const pair = Counter.pair();
      const counter = new Counter({ start: 10 });
      counter.merge(pair);
      expect(counter.value, 13);
      const same = counter.itself();
      expect(same.isSameObject(counter), true, "the same Swift object");
      same.value = 20;
      expect(counter.value, 20);
      expect(openBox({ counter, backup: pair[0] ?? null }), 21);
      expect(makeBox(4).counter.value, 4);
    },
  },
  {
    name: "dispose",
    async run() {
      const before = swiftDebug().objects;
      const counter = new Counter();
      expect(swiftDebug().objects, before + 1);
      counter.dispose();
      expect(swiftDebug().objects, before);
      counter.dispose();
      expect(swiftDebug().objects, before);
      expect(counter.isDisposed, true);
      await expectError(Error, () => counter.value);
      {
        using scoped = new Counter();
        await expectError(Error, () => scoped.merge([scoped, counter]));
      }
      expect(swiftDebug().objects, before);
    },
  },
  {
    name: "actors",
    async run() {
      const alice = await makeAccount({ owner: "Alice" });
      const bob = new Account({ owner: "Bob", balance: 0 });
      expect(alice.owner, "Alice");
      expect(await alice.deposit(10), 110);
      await alice.transfer(60, { to: bob });
      expect(await alice.balance, 50);
      expect(await bob.balance, 60);
      await expectError(BankErrorException, () => alice.transfer(60, { to: bob }));
      await Promise.all(Array.from({ length: 100 }, () => bob.deposit(1)));
      expect(await bob.balance, 160);
      expect((await collect(alice.countdown())).length, 51);
    },
  },
  {
    name: "synchronous callbacks",
    async run() {
      expect(mapValues([1, 2], { using: (v) => `v${v}` }), ["v1", "v2"]);
      // The callback can call Swift again.
      expect(mapValues([1], { using: (v) => `${add(v, 1)}` }), ["2"]);
      const error = await expectError(SwiftException, () =>
        mapValues([1], {
          using: () => {
            throw new Error("no");
          },
        }),
      );
      expect(error.message, "Error: no");
    },
  },
  {
    name: "event callbacks",
    async run() {
      const steps: string[] = [];
      const count = await countWithProgress({ to: 50, onProgress: (value, text) => steps.push(`${value} ${text}`) });
      expect(count, 50);
      // The events are in the queue before the result.
      expect(steps.length, 50);
      expect(steps.at(-1), "50 step 50");
    },
  },
  {
    name: "async callbacks",
    async run() {
      expect(await askHost("four", { answer: (q) => q.length }), 8);
      const late = await askHost("x", {
        answer: async () => {
          await sleep(5);
          return add(20, 1);
        },
      });
      expect(late, 42);
      const error = await expectError(SwiftException, () =>
        askHost("x", { answer: () => Promise.reject(new Error("no answer")) }),
      );
      expect(error.message.includes("no answer"), true);
    },
  },
  {
    name: "parallel callbacks",
    async run() {
      const total = await askHostInParallel({
        count: 500,
        answer: async (value) => {
          await sleep(value % 3);
          return value;
        },
      });
      expect(total, 124750);
    },
  },
  {
    name: "callback lifetime",
    async run() {
      const messages: string[] = [];
      const notifier = new Notifier();
      await notifier.setListener((message) => messages.push(message));
      await notifier.notify("one");
      await notifier.notify("two");
      await notifier.removeListener();
      await notifier.notify("three");
      expect(messages, ["one", "two"]);
      notifier.dispose();
    },
  },
  {
    name: "cancel during a callback",
    async run() {
      const controller = new AbortController();
      const asked = Promise.withResolvers<void>();
      const answer = Promise.withResolvers<number>();
      const call = expectError(SwiftCancelledError, () =>
        askHost(
          "x",
          {
            answer: () => {
              asked.resolve();
              return answer.promise;
            },
          },
          { signal: controller.signal },
        ),
      );
      await asked.promise;
      controller.abort();
      await call;
      // An answer that comes too late has no effect.
      answer.resolve(1);
      await sleep(5);
    },
  },
  {
    name: "byte order mark",
    run() {
      expect(greet("\ufeff", { times: 1, punctuation: "" }), "Hello, \ufeff");
      expect(wordCounts("\ufeffa a"), new Map([["\ufeffa", 1], ["a", 1]]));
      expect(firstWord("\ufeff\ufeffb"), "\ufeff\ufeffb");
    },
  },
  {
    name: "names of generated code",
    run() {
      const names = { other: 1, value: "v", tag: [2] };
      expect(echoNames(names), names);
      expect(joinNames("a", "b", { r: "c", result: "d" }), "abcd");
      expect(callNames(5, (a, b) => a * b), 10);
    },
  },
  {
    name: "empty structs",
    run() {
      expect(echoNothing([{}, {}, {}]), [{}, {}, {}]);
    },
  },
  {
    name: "numbers that hosts cannot hold",
    async run() {
      const { objects } = swiftDebug();
      await expectError(RangeError, () => unreadableTicket());
      await expectError(RangeError, () => collect(unreadableTickets()));
      await eventually(() => swiftDebug().objects <= objects, "the objects next to the numbers are free");
    },
  },
  {
    name: "late answers",
    async run() {
      const { objects } = swiftDebug();
      expect(await askForAccount(() => new Account({ owner: "a", balance: 4 })), 4);
      for (let i = 0; i < 10; i++) {
        const controller = new AbortController();
        const answer = Promise.withResolvers<Account>();
        const asked = Promise.withResolvers<void>();
        const call = askForAccount(
          () => {
            asked.resolve();
            return answer.promise;
          },
          { signal: controller.signal },
        );
        await asked.promise;
        controller.abort();
        await expectError(SwiftCancelledError, () => call);
        await eventually(() => swiftDebug().pendingRequests === 0, "Swift forgets the request");
        const account = new Account({ owner: "late", balance: 5 });
        answer.resolve(account);
        await sleep(1);
        account.dispose();
      }
      await eventually(() => swiftDebug().objects <= objects + 1, "late objects are free");
    },
  },
  {
    name: "errors after a cancel",
    async run() {
      await eventually(() => swiftDebug().runningCalls === 0, "all calls end");
      const { objects } = swiftDebug();
      for await (const _ of stubbornStream()) break;
      await eventually(() => swiftDebug().runningCalls === 0, "the stream ends");
      await sleep(10);
      expect(swiftDebug().objects <= objects, true, "the object in the error is free");
    },
  },
  {
    name: "no leaks",
    async run() {
      await eventually(() => swiftDebug().runningCalls === 0, "all calls end");
      const { objects, blocks } = swiftDebug();
      for (let i = 0; i < 1000; i++) {
        const counter = new Counter({ start: i });
        expect(openBox({ counter, backup: counter }), 2 * i);
        counter.itself().dispose();
        counter.dispose();
        await expectError(BankErrorException, () => withdraw(1, { from: 0 }));
      }
      // Garbage collection can free older objects at the same time, so the count can also go down.
      if (swiftDebug().objects > objects) throw new Error(`${swiftDebug().objects - objects} objects leaked`);
      expect(swiftDebug().blocks, blocks, "blocks");
      expect(swiftDebug().runningCalls, 0, "calls");
    },
  },
];

export interface CheckResult {
  name: string;
  problem: string | null;
}

/** Runs all checks, prints one line for each and returns the number of failures. */
export async function runChecks(onResult: (result: CheckResult) => void = () => {}): Promise<number> {
  let failed = 0;
  for (const { name, run } of checks) {
    let problem: string | null = null;
    try {
      await Promise.race([
        run(),
        sleep(30000, undefined, { ref: false }).then(() => {
          throw new Error("timeout");
        }),
      ]);
    } catch (error) {
      problem = String(error);
      failed++;
    }
    console.log(`BRIDGE ${problem === null ? "PASS" : "FAIL"} ${name}${problem === null ? "" : `: ${problem}`}`);
    onResult({ name, problem });
  }
  console.log(`BRIDGE DONE ${checks.length - failed}/${checks.length} passed`);
  return failed;
}
