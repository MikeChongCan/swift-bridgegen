import type { RPCSchema } from "electrobun";

/** The messages between the main process, which calls Swift, and the window. */
export type DemoRPC = {
  bun: RPCSchema<{
    // The result comes with `finished`, so that the request does not wait for all checks.
    requests: { start: { params: undefined; response: string[] } };
  }>;
  webview: RPCSchema<{
    messages: {
      result: { name: string; problem: string | null };
      finished: { failed: number };
    };
  }>;
};
