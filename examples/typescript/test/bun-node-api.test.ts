import { test } from "bun:test";
import { nodeApiTransport } from "swift-bridgegen/node-api";
import { defineTests } from "./tests.ts";

// Bun can also load the addon for Node.js.
defineTests(test, { transport: nodeApiTransport });
