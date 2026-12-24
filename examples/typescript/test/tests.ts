import { execFile } from "node:child_process";
import { readFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { type LoadOptions, SwiftBridgeError, SwiftCancelledError } from "swift-bridgegen";
import {
  addLater,
  askHostInParallel,
  Counter,
  closeBridgeDemo,
  countWithProgress,
  loadBridgeDemo,
  numbersOnDemand,
  swiftDebug,
  ticks,
  waitForever,
} from "../src/bridge-demo.g.ts";
import { checks, eventually, expect } from "../src/checks.ts";
import { libraryPath } from "../src/library-path.ts";

type Test = (name: string, run: () => Promise<void>) => unknown;

/** The same tests for all runtimes and transports. */
export function defineTests(test: Test, options?: LoadOptions): void {
  loadBridgeDemo(libraryPath, options);

  test("the checks cover features.json", async () => {
    const features = JSON.parse(readFileSync(new URL("../../features.json", import.meta.url), "utf8"));
    expect(
      checks.map((check) => check.name),
      features,
    );
  });

  for (const check of checks) test(check.name, async () => check.run());

  test("load: calls, streams, callbacks and cancels at the same time", async () => {
    const end = performance.now() + 5000;
    let calls = 0;
    const worker = async (seed: number) => {
      while (performance.now() < end) {
        calls++;
        switch ((seed + calls) % 5) {
          case 0:
            expect(await addLater(seed, 1, { milliseconds: 0 }), seed + 1);
            break;
          case 1: {
            let next = 0;
            for await (const value of ticks({ count: 100 })) expect(value, next++);
            expect(next, 100);
            break;
          }
          case 2: {
            for await (const value of ticks({ count: 100000 })) if (value === 20) break;
            break;
          }
          case 3: {
            const controller = new AbortController();
            const waiting = waitForever({ signal: controller.signal }).then(
              () => "ended",
              (error) => error instanceof SwiftCancelledError,
            );
            await sleep(1);
            controller.abort();
            expect(await waiting, true);
            break;
          }
          default:
            expect(await askHostInParallel({ count: 20, answer: (value) => value }), 190);
            expect(await countWithProgress({ to: 20, onProgress: () => {} }), 20);
        }
      }
    };
    await Promise.all(Array.from({ length: 50 }, (_, seed) => worker(seed)));
    await eventually(() => swiftDebug().runningCalls === 0, "all calls end");
    expect(swiftDebug().blocks, 0, "blocks");
    if (calls < 1000) throw new Error(`only ${calls} calls`);
  });

  test("garbage collection releases Swift objects", async () => {
    const before = swiftDebug().objects;
    (() => {
      for (let i = 0; i < 10000; i++) new Counter({ start: i });
    })();
    await eventually(() => {
      if (typeof Bun !== "undefined") Bun.gc(true);
      else globalThis.gc?.();
      return swiftDebug().objects < before + 5000;
    }, "the finalizers run");
  });

  test("close cancels all calls, and the library can be loaded again", async () => {
    const outcome = (promise: Promise<unknown>) =>
      promise.then(
        () => "ended",
        (error) => (error instanceof SwiftCancelledError ? "cancelled" : String(error)),
      );
    const waiting = Array.from({ length: 100 }, () => outcome(waitForever()));
    const stream = numbersOnDemand();
    await stream.next();
    // Swift threads send events while the session closes.
    const busy = Array.from({ length: 100 }, () => outcome(countWithProgress({ to: 1000, onProgress: () => {} })));
    closeBridgeDemo();
    expect(new Set(await Promise.all([...waiting, ...busy])), new Set(["cancelled"]));
    let problem: unknown;
    try {
      swiftDebug();
    } catch (error) {
      problem = error;
    }
    expect(problem instanceof SwiftBridgeError, true);
    for (let i = 0; i < 20; i++) {
      loadBridgeDemo(libraryPath, options);
      void outcome(waitForever());
      expect(await addLater(1, i), 1 + i);
      closeBridgeDemo();
    }
    loadBridgeDemo(libraryPath, options);
    await eventually(() => swiftDebug().sessions === 1 && swiftDebug().runningCalls === 0, "old sessions end");
  });

  test("the process can end while Swift works", async () => {
    const script = fileURLToPath(new URL("exit-while-busy.ts", import.meta.url));
    const mode = options?.transport ? ["node-api"] : [];
    const runs = Array.from({ length: 10 }, () => {
      return new Promise<string>((resolve) => {
        execFile(process.execPath, [script, ...mode], (error, output) => resolve(`${error?.message ?? ""}${output}`));
      });
    });
    expect(new Set(await Promise.all(runs)), new Set(["exit\n"]));
  });
}
