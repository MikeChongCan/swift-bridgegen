import type { RPCSchema } from "electrobun";
import type { CheckResult } from "../../typescript/src/checks.ts";

/** The messages between the main process, which calls Swift, and the window. */
export type DemoRPC = {
  bun: RPCSchema<{
    requests: {
      subscribe: { params: undefined; response: { names: string[]; results: CheckResult[]; isRunning: boolean } };
    };
    messages: { start: undefined };
  }>;
  webview: RPCSchema<{
    messages: { result: CheckResult; finished: undefined };
  }>;
};
