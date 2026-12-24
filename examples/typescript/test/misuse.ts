import { setTimeout as sleep } from "node:timers/promises";
import { type LoadOptions, SwiftBridgeError, SwiftCancelledError } from "swift-bridgegen";
import {
  Account,
  AccountErrorException,
  addLater,
  askHost,
  Counter,
  closeBridgeDemo,
  countWithProgress,
  echoLater,
  failWithAccount,
  loadBridgeDemo,
  openBox,
  progressThenAccount,
  showAccounts,
  swiftDebug,
  waitForever,
} from "../src/bridge-demo.g.ts";
import { eventually, expect, profile } from "../src/checks.ts";
import { libraryPath } from "../src/library-path.ts";

type Test = (name: string, run: () => Promise<void>) => unknown;

async function errorOf(body: () => unknown): Promise<unknown> {
  try {
    await body();
  } catch (error) {
    return error;
  }
  return "no error";
}

/** Host code that does strange things while the bridge uses its values. */
export function defineMisuseTests(test: Test, options?: LoadOptions): void {
  test("an argument disposes the receiver", async () => {
    const counter = new Counter();
    const error = await errorOf(() =>
      counter.increment({
        get by() {
          counter.dispose();
          return 1;
        },
      }),
    );
    expect(String(error).includes("disposed"), true, String(error));
  });

  test("an object of another class", async () => {
    const account = new Account({ owner: "a", balance: 1 });
    const { objects } = swiftDebug();
    const error = await errorOf(() => openBox({ counter: account as unknown as Counter, backup: null }));
    expect(error instanceof TypeError, true, String(error));
    expect(swiftDebug().objects, objects);
  });

  test("an object of a closed library", async () => {
    const old = new Counter({ start: 1 });
    closeBridgeDemo();
    loadBridgeDemo(libraryPath, options);
    expect((await errorOf(() => openBox({ counter: old, backup: null }))) instanceof SwiftBridgeError, true);
    expect((await errorOf(() => old.increment())) instanceof SwiftBridgeError, true);
    expect((await errorOf(() => old.describe())) instanceof SwiftBridgeError, true);
    old.dispose();
  });

  test("an argument closes the library", async () => {
    const error = await errorOf(() =>
      echoLater({
        ...profile,
        get name() {
          closeBridgeDemo();
          return "x";
        },
      }),
    );
    loadBridgeDemo(libraryPath, options);
    expect(error instanceof SwiftBridgeError, true, String(error));
  });

  test("a call that fails releases its arguments", async () => {
    const disposed = new Counter();
    disposed.dispose();
    const other = new Counter();
    const { objects } = swiftDebug();
    await errorOf(() => disposed.merge([other]));
    expect(swiftDebug().objects, objects);
    other.dispose();
  });

  test("an argument cancels the call", async () => {
    const controller = new AbortController();
    const call = addLater(
      1,
      2,
      {
        get milliseconds() {
          controller.abort();
          return 5000;
        },
      },
      { signal: controller.signal },
    );
    const outcome = await Promise.race([errorOf(() => call), sleep(2000, "still waiting", { ref: false })]);
    expect(outcome instanceof SwiftCancelledError, true, String(outcome));
  });

  test("a changed options object does not change the callback", async () => {
    const callbacks = { answer: (_: string): number => 1 };
    const call = askHost("?", callbacks);
    callbacks.answer = () => 100;
    expect(await call, 2);
  });

  test("callbacks that are methods", async () => {
    class Answers {
      to = 3;
      amount = 41;
      answer(): number {
        return this.amount;
      }
      onProgress(value: number): void {
        this.amount += value;
      }
    }
    const answers = new Answers();
    expect(await askHost("?", answers), 82);
    await countWithProgress(answers);
    expect(answers.amount, 47);
  });

  test("a callback closes the library", async () => {
    await eventually(() => swiftDebug().runningCalls === 0, "all calls end");
    const { objects } = swiftDebug();
    let events = 0;
    const others = [errorOf(() => waitForever()), errorOf(() => addLater(1, 2, { milliseconds: 0 }))];
    const call = errorOf(() =>
      progressThenAccount({
        onProgress: (_, account) => {
          events++;
          account.dispose();
          closeBridgeDemo();
        },
      }).then((account) => account.dispose()),
    );
    // Now all events are in one batch.
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 100);
    // Calls end as cancelled, also if their result is in the batch.
    for (const error of [await call, ...(await Promise.all(others))]) {
      if (!(error instanceof SwiftCancelledError)) throw new Error(`expected a cancelled call, got ${String(error)}`);
    }
    loadBridgeDemo(libraryPath, options);
    expect(events, 1);
    expect(swiftDebug().objects <= objects, true, `${swiftDebug().objects - objects} objects leaked`);
  });

  test("a synchronous callback closes the library", async () => {
    await eventually(() => swiftDebug().runningCalls === 0, "all calls end");
    const { objects } = swiftDebug();
    let calls = 0;
    const error = await errorOf(() =>
      showAccounts(3, (account) => {
        calls++;
        account.dispose();
        closeBridgeDemo();
        return true;
      }),
    );
    loadBridgeDemo(libraryPath, options);
    expect(String(error).includes("cannot run synchronous callbacks"), true, String(error));
    expect(calls, 1);
    expect(swiftDebug().objects <= objects, true, `${swiftDebug().objects - objects} objects leaked`);
  });

  test("an error with an object", async () => {
    const error = await errorOf(() => failWithAccount());
    if (!(error instanceof AccountErrorException)) throw error;
    expect(error.message, '{"account":"Account"}');
    expect(await error.value.account.balance, 1);
    error.value.account.dispose();
  });

  test("signals that wait while the library closes", async () => {
    for (let i = 0; i < 20; i++) {
      const calls = Array.from({ length: 20 }, () => errorOf(() => countWithProgress({ to: 50, onProgress: () => {} })));
      calls.push(errorOf(() => waitForever()));
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5);
      closeBridgeDemo();
      // Longer than any delay that the runtime could use before it frees something.
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 150);
      await Promise.all(calls);
      loadBridgeDemo(libraryPath, options);
    }
    await sleep(200);
  });
}
