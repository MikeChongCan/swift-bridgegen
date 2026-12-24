import { nodeApiTransport } from "swift-bridgegen/node-api";
import { countWithProgress, loadBridgeDemo, numbersOnDemand, waitForever } from "../src/bridge-demo.g.ts";
import { libraryPath } from "../src/library-path.ts";

// Ends the process while many Swift tasks send events. It must not crash.
loadBridgeDemo(libraryPath, process.argv[2] === "node-api" ? { transport: nodeApiTransport } : {});
for (let i = 0; i < 50; i++) {
  void waitForever();
  void countWithProgress({ to: 2000, onProgress: () => {} });
  void numbersOnDemand().next();
}
setTimeout(() => {
  console.log("exit");
  process.exit(0);
}, 50);
