# swift-bridgegen

> **This project has moved.** It lives on, with its history, in
> [swift-flutter-host/bridge](https://github.com/MikeChongCan/swift-flutter-host/tree/main/bridge). This repository gets no more changes.

Write shared logic in Swift. Call it from Dart (Flutter) and TypeScript (Bun, Electrobun, Node.js) through generated,
type-safe bindings. The idea is that of [flutter_rust_bridge](https://github.com/fzyzcjy/flutter_rust_bridge), for Swift.

**Status: proof of concept.** All features below have tests, but nobody has used it in production, and the API can change.

```swift
import SwiftBridge

@BridgeExport
public struct Profile { public var name: String; public var tags: [String] }

@BridgeExport
public func loadProfile(id: Int) async throws -> Profile { … }

@BridgeExport
public func countdown(from start: Int) -> AsyncStream<Int> { … }
```

```dart
final profile = await loadProfile(id: 7);
await for (final n in countdown(from: 3)) print(n);
```

```ts
const profile = await loadProfile({ id: 7 });
for await (const n of countdown({ from: 3 })) console.log(n);
```

There is no Objective-C, JNI, platform channel or JSON between the two sides. Generated Swift functions with a plain C ABI
exchange bytes. Your Swift code and the runtime do not need Foundation.

## What works

Structs, enums with payload, classes and actors with `dispose()`, typed errors, `async` with cancellation, `AsyncSequence`
as a stream with backpressure and cancellation, callbacks from Swift (events, async with a result, synchronous),
optionals, arrays, sets, dictionaries, bytes, default arguments. See [supported Swift](docs/supported-swift.md). Everything
else is a generator error with file and line.

## Platforms

The same 40 feature checks ([list](examples/features.json)) run everywhere. "Tests" adds load, garbage collection, isolates,
shutdown and misuse tests. Nothing here was tested on an Intel Mac, a real iPhone, or arm64 Linux or Windows.

| Host | Platform | Built | Ran |
| --- | --- | --- | --- |
| Flutter | macOS arm64 | release app | app 40/40, tests 46/46 |
| Flutter | iOS simulator arm64 | debug app | app 40/40 |
| Flutter | iOS device arm64 | release app, not signed | not run |
| Flutter | Android arm64 | release APK | app 40/40 on a real Pixel 3 XL (Android 12) |
| Flutter | Android x86_64 | release APK | not run |
| Flutter | Linux x86_64 | release app | app 40/40 (virtual display), tests 46/46 |
| Flutter | Windows x86_64 | release app | checks 40/40 from the console, tests 46/46. The window was not checked |
| Bun (`bun:ffi`) | macOS arm64, Linux x86_64, Windows x86_64 | – | tests 57/57 on each |
| Bun (Node-API addon) | macOS arm64, Linux x86_64, Windows x86_64 | – | tests 57/57 on each |
| Node.js 26 | macOS arm64, Linux x86_64, Windows x86_64 | – | tests 57/57 on each |
| Electrobun 2.0.8 | macOS arm64 | dev and stable app | app 40/40 |
| Electrobun 2.0.8 | Windows x86_64 | dev app | checks 40/40 in the main process. The window was not checked |
| Web | – | no | not planned |

Versions: Swift 6.4.4, Flutter 3.50, Bun 1.5.0 (Electrobun has its own Bun 1.4.4), Node.js 26.

| ![Flutter on macOS](docs/images/flutter-macos.png) | ![Flutter on the iOS simulator](docs/images/flutter-ios-simulator.png) | ![Electrobun](docs/images/electrobun-macos.png) |
| --- | --- | --- |

> **`bun:ffi` is experimental.** Bun says so in its documentation, and swift-bridgegen uses its thread-safe callbacks. The tests put
> load on them (calls, streams, callbacks and cancels at the same time, and exit while Swift works). If you do not want this
> risk, use the Node-API addon in Bun too: `loadMyCore(path, { transport: nodeApiTransport })`.

## Quick start

You need Swift 6.4 or newer.

**1. The Swift package.** The library must be dynamic.

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MyCore",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [.library(name: "MyCore", type: .dynamic, targets: ["MyCore"])],
    dependencies: [.package(name: "swift-bridgegen", path: "../swift-bridgegen")],
    targets: [.target(name: "MyCore", dependencies: [.product(name: "SwiftBridge", package: "swift-bridgegen")])]
)
```

**2. Mark the API** with `@BridgeExport`, as above.

**3. Generate.** Run this after each change of the API. `--check` only compares, for CI.

```sh
swift run --package-path ../swift-bridgegen/generator swift-bridgegen \
  --module MyCore --sources Sources/MyCore --swift-out Sources/MyCore/Generated/MyCore.g.swift \
  --dart-out ../app/lib/src/my_core.g.dart --dart-asset package:my_app/src/my_core.g.dart \
  --ts-out ../app/src/my-core.g.ts
```

**4. Use it** in [Flutter](docs/hosts.md#flutter), [Bun and Node.js](docs/hosts.md#bun-and-nodejs) or
[Electrobun](docs/hosts.md#electrobun).

## How it works

```
 your Swift + @BridgeExport ──► swift-bridgegen ──► MyCore.g.swift   C functions, compiled into your library
                                (swift-syntax)  ├─► my_core.g.dart   for dart:ffi
                                                └─► my-core.g.ts     for bun:ffi or the Node-API addon
```

- The generator parses the source, makes a model that knows no host, and has one emitter for each host.
- Arguments and results are bytes in a [documented format](docs/abi.md). Each side copies, so nobody shares memory.
  Synchronous functions with only numbers and `Bool` skip this and are direct C calls.
- Classes and actors are handles with one strong reference. `dispose()` releases it at once, a finalizer later.
- Results of async calls, stream elements and callbacks go into a queue in Swift. Swift tells the host with one small C call from any
  thread, and the host reads the queue in its event loop. For Dart, that call is `Dart_PostCObject`, so there is no C code to compile.
- `@BridgeExport` is a marker. Its compiler plugin does not use swift-syntax, which keeps your first release build short.

[docs/abi.md](docs/abi.md) is enough to add a host for another language.

## Sizes

The example library has 58 exported functions, 9 structs, 5 enums and 3 classes, and does not use Foundation.

| Platform | Swift library | In the app |
| --- | --- | --- |
| Android arm64 | 6.5 MB (2.3 MB compressed) + `libc++_shared.so` 1.4 MB (0.5 MB) | APK 15.6 MB without Swift, 23.5 MB with it |
| Android x86_64 | 6.9 MB + `libc++_shared.so` 1.4 MB | APK 16.8 MB without, 25.1 MB with |
| Linux x86_64 | 7.2 MB | |
| Windows x86_64 | 9.6 MB | |
| macOS arm64 | 0.50 MB (iOS: 0.29 MB) | the Swift runtime is a part of macOS and iOS |

Most of it is the Swift runtime, which you pay once. On Windows we also measured the runtime as separate DLLs: 0.8 MB + 6.9 MB.
We link it statically, [because](docs/hosts.md#windows) one file is easier to ship. `import Foundation` adds much more.

## Limits

Read [docs/limits.md](docs/limits.md) before you use this. The most important ones:

- **A Swift trap ends the app.** Force unwrap of nil, index out of range, integer overflow, `fatalError`: no host can catch it.
- Event callbacks (`(…) -> Void`) have no backpressure.
- `@MainActor` code cannot be exported.

## Develop

```sh
swift test                             # runtime
swift test --package-path generator    # generator: golden files, diagnostics, odd names in every position
generator/Tests/compile-odd-inputs.sh generate swift typescript dart   # compile what it makes for odd names
examples/generate.sh --check           # are the example bindings up to date?
bun install && cd examples/typescript && node build-swift.ts && bun run test:bun && bun run test:node
cd examples/flutter && flutter test
```

## License

[MIT](LICENSE)
