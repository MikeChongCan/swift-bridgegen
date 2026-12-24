import { fileURLToPath } from "node:url";
import { buildSwiftLibrary } from "swift-bridgegen/build";

const path = await buildSwiftLibrary({
  packagePath: fileURLToPath(new URL("../swift", import.meta.url)),
  product: "BridgeDemo",
  outputFolder: fileURLToPath(new URL("lib", import.meta.url)),
});
console.log(path);
