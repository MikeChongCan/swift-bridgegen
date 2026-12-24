import { expect, test } from "bun:test";
import { join } from "node:path";
import { suffix } from "bun:ffi";
import features from "../../features.json";
import { loadBridgeDemo } from "../src/bridge-demo.g.ts";
import { checks } from "../src/checks.ts";

loadBridgeDemo(join(import.meta.dir, `../lib/libBridgeDemo.${suffix}`));

test("the checks cover features.json", () => {
  expect(checks.map((check) => check.name)).toEqual(features);
});

for (const check of checks) test(check.name, async () => check.run());
