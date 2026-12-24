# Limits

## Traps

Swift stops the process on a force unwrap of nil, an index out of range, an integer overflow, a failed `precondition`, or
`fatalError`. The host cannot turn that into an exception. Check input in Swift and `throw`.

## Concurrency

- **Cancellation is cooperative**, as always in Swift. The host's `Future` or `Promise` ends when the Swift function
  returns or throws. A function that never checks for cancellation runs to its end.
- **Streams have backpressure.** The host asks for up to 16 elements ahead. Swift does not ask the sequence for more. But an
  `AsyncStream` with its default buffer still collects what its producer yields: use `bufferingPolicy` for fast producers.
- **Event callbacks have no backpressure.** Swift does not wait for the host. A Swift loop that calls a `(…) -> Void`
  callback millions of times fills memory. Use a stream or an `async throws` callback there.
- **Synchronous functions block** the calling thread: the UI isolate in Flutter, the event loop in Bun and Node.js. Use `async`
  for work that takes long. `async` functions run on Swift's thread pool.
- **`@MainActor` cannot be exported.** Bun, Node.js and Flutter on Linux, Windows and Android do not run Swift's main queue.
  Swift code that hops to the main actor by itself waits forever there.
- A synchronous callback must finish on the calling thread. It cannot return a `Future` or `Promise`.

## Lifetime

- Call `dispose()` for objects that hold much memory. Without it, the garbage collector decides when Swift releases them.
- TypeScript: leave a `for await` loop with `break`, `return` or an error, and the stream is cancelled. If you call `next()`
  by hand, call `return()` at the end.
- An escaping callback stays registered until Swift releases the closure.
- Each Dart isolate has its own session. When it ends, Swift cancels its calls. Swift objects cannot go to another isolate.
- After hot restart in Flutter, calls of the old isolate are cancelled in the same way. This was not tested separately.

## Values

- Structs and enums are copies. A change in the host does not change Swift.
- A Dart or JavaScript string with half of a surrogate pair is not valid Unicode. That half becomes U+FFFD.
- TypeScript: `Int` must be a safe integer (2^53 - 1). Use `Int64` for a `bigint`.
- An `Int` or `UInt` from Swift that the host cannot hold gives a `RangeError`, and the complete result is lost.
- One value has at most 2^32 - 1 elements or bytes.
- Only 64-bit platforms.

## Tools

- The generator reads source text. It does not see types from other modules, macros, or declarations in `#if`.
- Bindings and library must come from the same generator run. The host compares a hash at the start and refuses a wrong library.
- A synchronous function with only numbers does not go through the bytes. It cannot report an error of the bridge.
- Some names that Swift allows are errors, because they have a meaning in Dart, TypeScript or the generated code. Use
  `@BridgeExport("otherName")` for functions and members.
- Swift's build cache has absolute paths. If you move or copy a project folder, run `flutter clean`, or delete `.build` for TypeScript.
