# Supported Swift

The generator reads the source of one module. It does not run the compiler, so types of exported declarations must be
written out. Everything that it does not support is an error with file and line, never a missing binding. One case is only a
warning: a default value that is not a literal or an enum case. Then hosts must always give the argument.

## What you can mark with `@BridgeExport`

| Swift | Dart | TypeScript (Bun, Node.js) |
| --- | --- | --- |
| top-level function | function | function |
| parameter without a label (`_ x`) | positional | positional |
| parameter with a label | named | property of an options object |
| default value (literals and enum cases) | default value | optional property |
| `throws` | throws | throws |
| `async` | `Future`, optional `CancellationToken` | `Promise`, optional `{ signal }` |
| returns `AsyncStream`, `AsyncThrowingStream`, `some AsyncSequence` | `Stream` | `SwiftStream` (async iterator) |
| struct | immutable class with `==` | interface |
| enum without payload | enum (with `rawValue`) | string union, `<Name>RawValue` |
| enum with payload | sealed class | discriminated union on `kind` |
| struct or enum that is an `Error` | the type is an `Exception` | thrown as `<Name>Exception` with `value` |
| class | class with `dispose()` | class with `dispose()` and `using` |
| actor | same, all members return a `Future` | same, all members return a `Promise` |

In a class or actor, mark each member to export: `init`, methods, `static` methods, properties, also in extensions.
Structs and enums are copied, so hosts see all stored properties and cases, and no methods.

`@BridgeExport("name")` gives a function or member another name in hosts. Overloads need it. A second `init` becomes a named
constructor (Dart) or a static method (TypeScript).

Only names with ASCII letters, digits and `_` work. Hosts change some names: a keyword gets a `_` at the end (`default_`), and
Dart removes a `_` at the start. If two names become the same, or a name would hide something, you get an error. In Dart, a
default value of `UInt64? = 1` or `[UInt8]? = []` is an error too, because Dart has no constant for it and null means nil.

## Types

| Swift | Dart | TypeScript |
| --- | --- | --- |
| `Bool` | `bool` | `boolean` |
| `Int`, `UInt` | `int` | `number` |
| `Int8` … `Int32`, `UInt8` … `UInt32` | `int` | `number` |
| `Int64` | `int` | `bigint` |
| `UInt64` | `BigInt` | `bigint` |
| `Float`, `Double` | `double` | `number` |
| `String` | `String` | `string` |
| `[UInt8]` | `Uint8List` | `Uint8Array` |
| `[T]`, `Set<T>`, `[K: V]` | `List`, `Set`, `Map` | array, `Set`, `Map` |
| `T?` | `T?` | `T \| null` |

A number that does not fit is a `RangeError`, in both directions. In TypeScript an `Int` must be a safe integer (up to
2^53 - 1); use `Int64` for more. Set elements and dictionary keys must be `String`, `Bool` or integers. Type aliases work.

## Closures as parameters

| Swift | Meaning |
| --- | --- |
| `@escaping @Sendable (A) -> Void` | Swift calls it from any thread and does not wait. The host runs it later, in order |
| `@escaping @Sendable (A) async throws -> R` | Swift waits for the answer. The host function can be async |
| `(A) throws -> R`, not escaping, in a synchronous function | runs at once, on the calling thread |

A callback that returns a value must be `throws`, because host code can fail. Swift then gets a `BridgeHostError`.

## Rules for concurrency

- A class that is used in an `async` function, a stream or an escaping callback must be `Sendable` (or an actor).
- `@MainActor` declarations are not supported: Dart, Bun and Node.js do not run Swift's main queue on every platform.

## Not supported

Generics, protocols, tuples, `inout`, variadic parameters, nested types, subscripts, operators, global variables, failable or
async initializers, class inheritance between exported types, declarations in `#if`, typed throws in callbacks, closures in
other types, `Data`, `Date` and `URL` (they need Foundation).
