import { fileURLToPath } from "node:url";
import { libraryFileName } from "swift-bridgegen/build";

/** Where `build-swift.ts` puts the library. */
export const libraryPath = fileURLToPath(new URL(`../lib/${libraryFileName("BridgeDemo")}`, import.meta.url));
