import { join } from "node:path";
import { suffix } from "bun:ffi";
import { closeBridgeDemo, loadBridgeDemo } from "./bridge-demo.g.ts";
import { runChecks } from "./checks.ts";

loadBridgeDemo(join(import.meta.dir, `../lib/libBridgeDemo.${suffix}`));
const failed = await runChecks();
closeBridgeDemo();
process.exitCode = failed === 0 ? 0 : 1;
