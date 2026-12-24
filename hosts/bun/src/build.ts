import { copyFile, mkdir } from "node:fs/promises";
import { join } from "node:path";
import { suffix } from "bun:ffi";

export interface BuildOptions {
  /** The folder with `Package.swift`. */
  packagePath: string;
  /** A library product with `type: .dynamic`. */
  product: string;
  /** Where the library goes. */
  outputFolder: string;
  configuration?: "release" | "debug";
}

/** Builds a Swift library for this computer and returns its path. On Linux the library contains the Swift runtime. */
export async function buildSwiftLibrary(options: BuildOptions): Promise<string> {
  const command = [
    "swift",
    "build",
    "--package-path",
    options.packagePath,
    "--configuration",
    options.configuration ?? "release",
    "--product",
    options.product,
    ...(process.platform === "linux" ? ["--static-swift-stdlib", "-Xlinker", "-s"] : []),
  ];
  await run(command);
  const folder = (await run([...command, "--show-bin-path"])).trim().split("\n").at(-1) ?? "";
  const name = `lib${options.product}.${suffix}`;
  await mkdir(options.outputFolder, { recursive: true });
  const target = join(options.outputFolder, name);
  await copyFile(join(folder, name), target);
  return target;
}

async function run(command: string[]): Promise<string> {
  const child = Bun.spawn(command, { stdout: "pipe", stderr: "pipe" });
  const [output, errors, code] = await Promise.all([
    new Response(child.stdout).text(),
    new Response(child.stderr).text(),
    child.exited,
  ]);
  if (code !== 0) throw new Error(`${command.join(" ")}\nfailed with exit code ${code}\n${output}\n${errors}`);
  return output;
}
