import type { ElectrobunConfig } from "electrobun";

const library = { darwin: "libBridgeDemo.dylib", linux: "libBridgeDemo.so", win32: "BridgeDemo.dll" }[
  process.platform as "darwin" | "linux" | "win32"
];

export default {
  app: {
    name: "swift-bridgegen demo",
    identifier: "dev.swiftbridgegen.electrobun",
    version: "0.1.0",
  },
  build: {
    mainProcess: "bun",
    bun: { entrypoint: "src/main/index.ts" },
    views: { main: { entrypoint: "src/view/index.ts" } },
    copy: {
      "src/view/index.html": "views/main/index.html",
      // The Swift library goes into the app. src/main/index.ts loads it from there.
      [`../typescript/lib/${library}`]: `lib/${library}`,
    },
    mac: { bundleCEF: false },
    linux: { bundleCEF: false },
    win: { bundleCEF: false },
  },
} satisfies ElectrobunConfig;
