# ABI, codec and events

This is everything that a host needs. The Dart and TypeScript hosts use only this. The current ABI version is 2. It is
part of the interface hash, so files from different versions do not work together.

## Symbols

All functions have the C calling convention. For a Swift module `M`:

- `sbg_M__<name>`: runtime functions, the same for every module (below).
- `sbg_M_<function>`, `sbg_M_<Type>_<member>`: exported API. Initializers are `sbg_M_<Type>_init`, or the name in
  `@BridgeExport("name")`. Properties are `sbg_M_<Type>_get_<name>` and `sbg_M_<Type>_set_<name>`.

## Codec

Little endian, no alignment, no padding, no type information.

| Swift | Bytes |
| --- | --- |
| `Bool` | 1 byte: 0 or 1 |
| `Int8` … `Int64`, `UInt8` … `UInt64` | 1, 2, 4 or 8 bytes |
| `Int`, `UInt` | always 8 bytes |
| `Float`, `Double` | IEEE 754, 4 or 8 bytes |
| `String` | byte count (`UInt32`), then UTF-8 |
| `T?` | `Bool`, then the value if it is 1 |
| `[T]`, `Set<T>` | element count (`UInt32`), then the elements. `[UInt8]` is the same |
| `[K: V]` | entry count (`UInt32`), then key, value, key, value … |
| struct | the stored properties, in the order of the source. Without stored properties: one byte 0 |
| enum | case index (`UInt32`), then the payload values |
| class, actor | object address (8 bytes). It **moves one strong reference** to the receiver |
| callback | id that the host chose (8 bytes), unique in its session |

Every value has at least one byte. So an element count larger than the number of bytes that are left is an error, and a
reader must check that before it makes room for the elements.

Examples: `1` as `Int` is `01 00 00 00 00 00 00 00`. `"hé"` is `03 00 00 00 68 c3 a9`. `[Int16](1, 2)` is
`02 00 00 00 01 00 02 00`. `["a": true]` is `01 00 00 00 01 00 00 00 61 01`.

## Memory

- **Input bytes** belong to the host. Swift copies them before the function returns.
- **Blocks** are the bytes that Swift returns: one `malloc` allocation with the length (`UInt64`), then the bytes. The host
  copies what it needs and calls `free`.
- **Objects**: a host that sends an object first calls `retain`, because Swift takes over that reference. A host that
  receives an object owns one reference and calls `release` once. The `object` parameter of a method is only borrowed.
- If a host cannot read a value, for example because a number does not fit, it must still read to the end and release the
  objects in it.

## Runtime functions

```c
typedef int8_t   (*signal_t)(int64_t context, void *zeros);
typedef uint8_t *(*callback_t)(int64_t context, int64_t id, const uint8_t *bytes, int64_t length);

uint64_t interface_hash(void);
void    *open(signal_t signal, int64_t context, callback_t callback);
void     close(void *session);
uint8_t *drain(void *session);
void     cancel(void *session, int64_t call);
void     credit(void *session, int64_t call, int64_t count);
bool     reply(void *session, int64_t request, const uint8_t *bytes, int64_t length);
uint8_t *alloc(int64_t length);
void     free(uint8_t *block);
void     retain(void *object);
void     release(void *object);
int64_t  debug_count(int32_t kind);  // 0 objects, 1 blocks, 2 sessions, 3 running calls, 4 open requests
```

Compare `interface_hash` with the hash in the generated file before anything else.

A **session** is one host context: a Dart isolate, or a JavaScript context. Open one, and close it when the context ends.
`close` cancels all calls. After it returns, Swift does not call `signal` again. Do not use the session after `close`.

### Signal

Swift puts events in a queue. If the queue was empty since the last `drain`, Swift calls `signal(context, zeros)`.
`context` is the value from `open`. `zeros` are 64 zero bytes that belong to the session: use them only during the call. It can come from any thread, and Swift holds a lock. So `signal` must return at once and must not
call the library. It only has to make the event loop of the host call `drain` later. Swift ignores the result.

The parameters let a host use an existing function. Dart gives `Dart_PostCObject` and its port, and
`zeros` is an empty message for it, so it needs no native code. `signal` can also be null: then the host calls `drain` from time to time.

## Exported functions

There are three shapes.

**Direct**, for synchronous functions that do not throw and have only numbers (not `UInt` and `UInt64`) and `Bool`:

```c
int64_t sbg_M_add(int64_t a, int64_t b);
double  sbg_M_Type_scale(void *object, double by);
uint64_t sbg_M_add__slots(const uint64_t *arguments);  // for hosts that cannot call every signature
```

`Int` is `int64_t`. The host checks ranges. In the slots variant every argument and the result is 64 bits: integers are
sign-extended or zero-extended, `Float` and `Double` are their bits.

**Synchronous**:

```c
uint8_t *sbg_M_f(void *session, [void *object,] const uint8_t *arguments, int64_t length);
```

`arguments` has the parameters one after the other. The result is a block with a status:

| Status byte | Then |
| --- | --- |
| 0 value | the result (nothing for `Void`) |
| 1 exported error | index of the error type (`UInt32`), then its value. Index: exported error types sorted by name |
| 2 other error | type name (`String`), description (`String`) |
| 3 cancelled | nothing. Swift threw `CancellationError` |
| 4 bridge error | description (`String`). The arguments were not valid |

**Asynchronous functions and streams**:

```c
void sbg_M_f(void *session, int64_t call, [void *object,] const uint8_t *arguments, int64_t length);
```

`call` is an id that the host chooses, unique in the session. The result comes as an event.

## Events

`drain` returns null, or a block with all events since the last call:

```
kind: UInt8, id: Int64, length: UInt64, payload: length bytes
```

| Kind | Id | Payload |
| --- | --- | --- |
| 0 result | call | status and value, as above. It is the last event of the call |
| 1 stream element | call | the element |
| 2 callback event | callback | the arguments of a `(…) -> Void` callback |
| 3 callback request | callback | request id (`Int64`), then the arguments of an `async throws` callback |
| 4 callback release | callback | nothing. Swift does not use the callback any more |

- `cancel` cancels the Swift task. The call still ends with event 0. Until then, the host must decode elements that come,
  because they can own object references.
- A stream sends an element only if it has credit. `credit` adds some. Without credit Swift does not ask the sequence for the
  next element.
- The host answers a request with `reply`: one byte 0 and the value, or one byte 1 and an error text (`String`).
  The result is false if Swift does not wait any more, because the call was cancelled. Then the host still owns the
  references in the bytes and must release them.
- After `close` during a callback, the host must still read the other events that it got from `drain`, for the same reason.

A callback of the style `(…) throws -> R` works differently: during the synchronous call, Swift calls `callback` from `open`
on the same thread. The host returns a block that it made with `alloc`. The bytes are the same as for `reply`.
A callback can close the session. Then Swift does not call the host again, also not in the same function.

## A new host

1. An emitter that reads the model in `generator/Sources/BridgegenCore/Model.swift`. Copy one of the two existing emitters.
2. A runtime: codec, session, calls, streams, callbacks, object wrappers with a finalizer.
3. The checks in `examples/features.json`, with the library in `examples/swift`.

The Swift side needs no change.
