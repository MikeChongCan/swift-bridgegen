import { Electroview } from "electrobun/view";
import type { DemoRPC } from "../rpc.ts";

const list = document.querySelector("ul") as HTMLUListElement;
const title = document.querySelector("h1") as HTMLHeadingElement;
const button = document.querySelector("button") as HTMLButtonElement;
const rows = new Map<string, HTMLLIElement>();
const results = new Map<string, string | null>();

const rpc = Electroview.defineRPC<DemoRPC>({
  handlers: {
    requests: {},
    messages: {
      result: ({ name, problem }) => {
        results.set(name, problem);
        show();
      },
      finished: () => {
        button.disabled = false;
      },
    },
  },
});
new Electroview({ rpc });

function show(): void {
  for (const [name, row] of rows) {
    const problem = results.get(name);
    row.className = problem === undefined ? "" : problem === null ? "pass" : "fail";
    row.textContent = problem ? `${name}: ${problem}` : name;
  }
  const passed = [...results.values()].filter((problem) => problem === null).length;
  const failed = results.size - passed;
  title.textContent = `${passed}/${rows.size || "…"} passed${failed > 0 ? `, ${failed} FAILED` : ""}`;
}

button.addEventListener("click", () => {
  button.disabled = true;
  results.clear();
  show();
  rpc.send.start();
});

const state = await rpc.request.subscribe();
for (const name of state.names) {
  const row = document.createElement("li");
  rows.set(name, row);
  list.append(row);
}
for (const { name, problem } of state.results) results.set(name, problem);
button.disabled = state.isRunning;
show();
