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

async function start(): Promise<void> {
  button.disabled = true;
  results.clear();
  const names = await rpc.request.start();
  if (rows.size === 0) {
    for (const name of names) {
      const row = document.createElement("li");
      rows.set(name, row);
      list.append(row);
    }
  }
  show();
}

button.addEventListener("click", start);
void start();
