import { join } from "node:path";
import { buildSwiftLibrary } from "swift-bridgegen/build";

const path = await buildSwiftLibrary({
  packagePath: join(import.meta.dir, "../swift"),
  product: "BridgeDemo",
  outputFolder: join(import.meta.dir, "lib"),
});
console.log(path);
