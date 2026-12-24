# Hosts

## Flutter

The example is [examples/flutter](../examples/flutter). Add the packages, and a build hook that runs `swift build`:

```yaml
dependencies:
  hooks: ^2.0.0
  swift_bridgegen:
    path: ../swift-bridgegen/hosts/dart
```

```dart
// hook/build.dart
import 'package:hooks/hooks.dart';
import 'package:swift_bridgegen/build.dart';

void main(List<String> arguments) => build(arguments, (input, output) async {
  await buildSwiftLibrary(
    input: input,
    output: output,
    packagePath: '../my_core',
    product: 'MyCore',
    assetName: 'src/my_core.g.dart', // the generated file, below lib/
  );
});
```

`flutter run`, `flutter build` and `flutter test` now build the Swift library and put it in the app. Import the generated file
and call the functions. There is nothing to load or initialize.

**macOS and iOS**: you need Xcode with Swift 6.4.

**Android**: build with a toolchain from [swift.org](https://www.swift.org/install/) (not the one in Xcode) and the Swift SDK
for Android of the same version. The hook uses the NDK that Flutter found and adds `libc++_shared.so`.

```yaml
hooks:
  user_defines:
    my_app:
      swift_android_sdk: swift-6.4.4-RELEASE_android   # from `swift sdk list`
      # swift: /path/to/toolchain/usr/bin/swift        # if `swift` in PATH is not from swift.org
```

If two plugins in your app ship `libc++_shared.so`, Gradle needs one rule to choose. We did not test this.

**Linux**: build on Linux of the same architecture. The Swift runtime is inside the library.

### Windows

Install Swift from swift.org and Visual Studio 2022 with the C++ tools, which Flutter needs too. The hook finds the Swift SDK next to
the toolchain. If `swift.exe` is not in `Path`, set the user define `swift`.

**Why the runtime is linked statically.** Swift on Windows has no stable ABI, so each app must ship the runtime. As DLLs these
are `swiftCore`, `swift_Concurrency`, `dispatch` and `BlocksRuntime`. They must be where Windows searches, which is another
place for `my_app.exe`, `bun.exe` and `node.exe`, and all Swift libraries in the process must use the same version. A static
library is one file of 9.6 MB, and not 7.7 MB in five files. We chose one file. Both ways need the Visual C++
runtime (`VCRUNTIME140.dll`, `MSVCP140.dll`).

If you link Swift statically in your own build, SwiftPM does not add all system libraries. `Package.swift` of swift-bridgegen does.

## Bun and Node.js

The example is [examples/typescript](../examples/typescript). The same code runs in both. The package is not on npm: build
it once in `hosts/typescript` with `bun install && bun run build`. This also compiles the addon for Node.js. Then, in your
project:

```sh
bun add ../swift-bridgegen/hosts/typescript   # or: npm install ../swift-bridgegen/hosts/typescript
```

```ts
import { buildSwiftLibrary } from "swift-bridgegen/build";

const path = await buildSwiftLibrary({ packagePath: "../my-core", product: "MyCore", outputFolder: "lib" });
```

```ts
import { loadMyCore, closeMyCore, add } from "./my-core.g.ts";

loadMyCore("/absolute/path/to/libMyCore.dylib"); // .so, .dll
add(1, 2);
closeMyCore(); // optional. Cancels all calls
```

An idle library does not keep the process alive, but a call that runs does. On Windows, run the build in an
"x64 Native Tools Command Prompt for VS 2022".

**How it calls Swift.**

| | Bun | Node.js |
| --- | --- | --- |
| Default | `bun:ffi`, no native code to build | a small generic Node-API addon in C |
| Other choice | the same addon: `loadMyCore(path, { transport: nodeApiTransport })` from `swift-bridgegen/node-api` | – |

The addon is the same for all libraries. You never write or generate C. We looked at `node:ffi` in Node.js 26 and did not use it: it is
experimental, and its callbacks must run on the thread that made them. Swift finishes work on other threads.

## Electrobun

The example is [examples/electrobun](../examples/electrobun). The main process is Bun, so it uses the package in the same way. Copy the
library into the app:

```ts
// electrobun.config.ts
copy: { "../my-core-build/libMyCore.dylib": "lib/libMyCore.dylib" },
```

```ts
// main process
import { RESOURCES_FOLDER } from "electrobun/main/paths";
loadMyCore(join(RESOURCES_FOLDER, "app/lib/libMyCore.dylib"));
```

Build the library first, then the app (`npx electrobun@2.0.8 build --env=dev`). The window cannot call Swift itself: send messages to the main
process, as in the example. We did not test code signing and notarization.
