import { execFile } from "node:child_process";
import { copyFile, mkdir } from "node:fs/promises";
import { join } from "node:path";

export interface BuildOptions {
  /** The folder with `Package.swift`. */
  packagePath: string;
  /** A library product with `type: .dynamic`. */
  product: string;
  /** Where the library goes. */
  outputFolder: string;
  configuration?: "release" | "debug";
}

/** The file name of a library on this computer. */
export function libraryFileName(product: string): string {
  switch (process.platform) {
    case "darwin":
      return `lib${product}.dylib`;
    case "win32":
      return `${product}.dll`;
    default:
      return `lib${product}.so`;
  }
}

/**
 * Builds a Swift library for this computer and returns its path.
 *
 * On Windows, use an "x64 Native Tools Command Prompt for VS 2022", because Swift needs the linker of Visual Studio.
 */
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
    // macOS has a Swift runtime. On other systems it goes into the library, so that the app needs no other files.
    ...(process.platform === "darwin" ? [] : ["--static-swift-stdlib"]),
    ...(process.platform === "linux" ? ["-Xlinker", "-s"] : []),
  ];
  await run(command);
  const folder = (await run([...command, "--show-bin-path"])).trim().split("\n").at(-1) ?? "";
  const name = libraryFileName(options.product);
  await mkdir(options.outputFolder, { recursive: true });
  const target = join(options.outputFolder, name);
  await copyFile(join(folder, name), target);
  return target;
}

function run([program = "", ...args]: string[]): Promise<string> {
  return new Promise((resolve, reject) => {
    execFile(program, args, { maxBuffer: 1 << 28 }, (error, output, errors) => {
      if (error) reject(new Error(`${error.message}\n${output}\n${errors}`));
      else resolve(output);
    });
  });
}
