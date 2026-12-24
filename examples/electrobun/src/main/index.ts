import { join } from "node:path";
import { BrowserView, BrowserWindow } from "electrobun/main";
import { RESOURCES_FOLDER } from "electrobun/main/paths";
import { libraryFileName } from "swift-bridgegen/build";
import { loadBridgeDemo } from "../../../typescript/src/bridge-demo.g.ts";
import { checks, runChecks } from "../../../typescript/src/checks.ts";
import type { DemoRPC } from "../rpc.ts";

// electrobun.config.ts copies the Swift library into the app.
loadBridgeDemo(join(RESOURCES_FOLDER, "app/lib", libraryFileName("BridgeDemo")));

let isRunning = false;

const rpc = BrowserView.defineRPC<DemoRPC>({
  handlers: {
    requests: {
      start: () => {
        if (!isRunning) {
          isRunning = true;
          void runChecks((result) => rpc.send.result(result)).then((failed) => {
            isRunning = false;
            rpc.send.finished({ failed });
          });
        }
        return checks.map((check) => check.name);
      },
    },
    messages: {},
  },
});

new BrowserWindow({
  title: "swift-bridgegen",
  url: "views://main/index.html",
  frame: { width: 860, height: 640, x: 200, y: 200 },
  rpc,
});
