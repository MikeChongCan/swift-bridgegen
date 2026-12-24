import { closeBridgeDemo, loadBridgeDemo } from "./bridge-demo.g.ts";
import { runChecks } from "./checks.ts";
import { libraryPath } from "./library-path.ts";

// The same file works with `bun src/main.ts` and `node src/main.ts`.
loadBridgeDemo(libraryPath);
const failed = await runChecks();
closeBridgeDemo();
process.exitCode = failed === 0 ? 0 : 1;
