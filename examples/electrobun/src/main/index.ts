import { join } from "node:path";
import { BrowserView, BrowserWindow } from "electrobun/main";
import { RESOURCES_FOLDER } from "electrobun/main/paths";
import { libraryFileName } from "swift-bridgegen/build";
import { loadBridgeDemo } from "../../../typescript/src/bridge-demo.g.ts";
import { type CheckResult, checks, runChecks } from "../../../typescript/src/checks.ts";
import type { DemoRPC } from "../rpc.ts";

// electrobun.config.ts copies the Swift library into the app.
loadBridgeDemo(join(RESOURCES_FOLDER, "app/lib", libraryFileName("BridgeDemo")));

const results = new Map<string, CheckResult>();
let isRunning = false;
/** Messages to a window that did not load its page yet are lost, so the window asks for them. */
let isSubscribed = false;

/** Starts all checks, if they do not run now. The window gets each result, and can ask for the earlier ones. */
function start(): void {
  if (isRunning) return;
  isRunning = true;
  results.clear();
  void runChecks((result) => {
    results.set(result.name, result);
    if (isSubscribed) rpc.send.result(result);
  }).then(() => {
    isRunning = false;
    if (isSubscribed) rpc.send.finished();
  });
}

const rpc = BrowserView.defineRPC<DemoRPC>({
  handlers: {
    requests: {
      subscribe: () => {
        isSubscribed = true;
        return { names: checks.map((check) => check.name), results: [...results.values()], isRunning };
      },
    },
    messages: { start },
  },
});

new BrowserWindow({
  title: "swift-bridgegen",
  url: "views://main/index.html",
  frame: { width: 860, height: 640, x: 200, y: 200 },
  rpc,
});

start();
