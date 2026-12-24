/// Tells the host that events wait in the queue. Swift can call it from any thread, while it holds a lock:
/// it must return at once and must not call into the library.
/// `context` is the value that the host gave to `open`. `zeros` points to 64 zero bytes of this session. Dart
/// needs them as an empty message, and can write to them while it sends it; other hosts ignore them. The result is
/// ignored.
public typealias BridgeSignal = @convention(c) (_ context: Int64, _ zeros: UnsafeMutableRawPointer) -> Int8

/// Runs a host callback on the thread of the current synchronous call. Arguments: the `context` of `open`, callback
/// id, argument bytes, length. Returns a block (from the `alloc` function of the library) that Swift frees.
public typealias BridgeSyncCallback = @convention(c) (
    Int64, Int64, UnsafePointer<UInt8>?, Int64
) -> UnsafeMutablePointer<UInt8>?

let liveSessions = Counter()
let runningCalls = Counter()
let pendingRequests = Counter()

enum EventKind: UInt8 {
    case result = 0
    case streamItem = 1
    case callbackEvent = 2
    case callbackRequest = 3
    case callbackRelease = 4
}

/// The bridge was closed while Swift waited for the host.
public struct BridgeClosedError: Error, CustomStringConvertible {
    public init() {}
    public var description: String { "the host closed the bridge" }
}

/// A host callback failed. `description` is the text of the host error.
public struct BridgeHostError: Error, CustomStringConvertible {
    public let description: String
    public init(description: String) { self.description = description }
}

/// One host context (a Dart isolate, a Bun runtime): its event queue, running calls and pending requests.
///
/// Rule for `lock`: never run or release foreign code while it is held. Task cancellation and closure
/// destruction can come back into the session.
public final class BridgeSession: @unchecked Sendable {
    private let lock = Lock()
    private let signal: BridgeSignal?
    private let context: Int64
    private let syncCallback: BridgeSyncCallback?
    /// Only `signal` uses it, under the lock and never after `close`.
    private let zeros = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 16)

    private var closed = false
    private var signalled = false
    private var queue = BridgeWriter()
    private var calls: [Int64: Call] = [:]
    private var requests: [Int64: any PendingRequest] = [:]
    private var lastRequest: Int64 = 0

    private struct Call {
        let task: Task<Void, Never>
        let gate: CreditGate?
    }

    private init(
        signal: BridgeSignal?, context: Int64, syncCallback: BridgeSyncCallback?
    ) {
        self.signal = signal
        self.context = context
        self.syncCallback = syncCallback
        zeros.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
        liveSessions.add(1)
    }

    deinit {
        zeros.deallocate()
        liveSessions.add(-1)
    }

    // MARK: Functions behind the C ABI

    /// `signal` can be null: then the host polls `drain`.
    public static func open(
        _ signal: BridgeSignal?, _ context: Int64, _ syncCallback: BridgeSyncCallback?
    ) -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(
            BridgeSession(signal: signal, context: context, syncCallback: syncCallback)
        ).toOpaque()
    }

    static func borrow(_ pointer: UnsafeMutableRawPointer) -> BridgeSession {
        Unmanaged<BridgeSession>.fromOpaque(pointer).takeUnretainedValue()
    }

    /// Cancels all calls and drops the queue. After it returns, Swift does not call `signal` again.
    public static func close(_ pointer: UnsafeMutableRawPointer) {
        Unmanaged<BridgeSession>.fromOpaque(pointer).takeRetainedValue().close()
    }

    /// Takes all queued events as one block, or null if there are none.
    public static func drain(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutablePointer<UInt8>? {
        let events = borrow(pointer).takeEvents()
        return events.isEmpty ? nil : makeBlock(events)
    }

    public static func cancel(_ pointer: UnsafeMutableRawPointer, _ id: Int64) {
        let session = borrow(pointer)
        session.lock.withLock { session.calls[id] }?.task.cancel()
    }

    public static func addCredit(_ pointer: UnsafeMutableRawPointer, _ id: Int64, _ count: Int64) {
        let session = borrow(pointer)
        session.lock.withLock { session.calls[id] }?.gate?.add(Int(count))
    }

    /// The answer to a callback request: a status byte (0 = value, 1 = error text), then the payload.
    /// Returns false if Swift does not wait any more. Then the host still owns the object references in the bytes.
    public static func reply(
        _ pointer: UnsafeMutableRawPointer, _ id: Int64, _ bytes: UnsafePointer<UInt8>?, _ length: Int64
    ) -> Bool {
        guard let request = borrow(pointer).takeRequest(id) else { return false }
        request.complete(BridgeReader(bytes, length))
        return true
    }

    fileprivate func callHost(_ id: Int64, _ bytes: [UInt8]) -> UnsafeMutablePointer<UInt8>? {
        // An earlier callback of the same call can close the session. Then the host has no functions any more.
        guard let syncCallback, !lock.withLock({ closed }) else { return nil }
        return bytes.withUnsafeBufferPointer { syncCallback(context, id, $0.baseAddress, Int64($0.count)) }
    }

    // MARK: Events

    func send(_ kind: EventKind, _ id: Int64, _ payload: BridgeWriter = BridgeWriter()) {
        let accepted = lock.withLock { () -> Bool in
            guard !closed else { return false }
            queue.fixed(kind.rawValue)
            queue.fixed(id)
            queue.fixed(UInt64(payload.bytes.count))
            queue.bytes.append(contentsOf: payload.bytes)
            queue.retained.append(contentsOf: payload.retained)
            if !signalled, let signal {
                signalled = true
                // Inside the lock, so that no signal can come after `close`.
                _ = signal(context, zeros)
            }
            return true
        }
        if !accepted { payload.discard() }
    }

    private func takeEvents() -> [UInt8] {
        lock.withLock {
            signalled = false
            defer { queue = BridgeWriter() }
            return queue.bytes
        }
    }

    private func close() {
        let (events, openCalls, openRequests) = lock.withLock {
            closed = true
            defer {
                queue = BridgeWriter()
                calls = [:]
                requests = [:]
            }
            return (queue, calls, requests)
        }
        events.discard()
        for call in openCalls.values { call.task.cancel() }
        pendingRequests.add(-Int64(openRequests.count))
        for request in openRequests.values { request.fail(BridgeClosedError()) }
    }

    // MARK: Calls

    func start(_ id: Int64, gate: CreditGate?, _ body: @escaping @Sendable () async -> BridgeWriter) {
        runningCalls.add(1)
        let started = lock.withLock { () -> Bool in
            guard !closed else { return false }
            // The task needs the lock to finish, so it cannot finish before it is in `calls`.
            calls[id] = Call(
                task: Task.detached {
                    let result = await body()
                    self.finish(id, result)
                }, gate: gate)
            return true
        }
        if !started { runningCalls.add(-1) }
    }

    private func finish(_ id: Int64, _ result: BridgeWriter) {
        let call = lock.withLock { calls.removeValue(forKey: id) }
        // Before the event, so that a host that got the last result sees no running call.
        runningCalls.add(-1)
        send(.result, id, result)
        _ = call
    }

    // MARK: Requests to the host

    fileprivate func register(_ request: any PendingRequest) -> Int64? {
        lock.withLock {
            guard !closed else { return nil }
            lastRequest += 1
            requests[lastRequest] = request
            pendingRequests.add(1)
            return lastRequest
        }
    }

    @discardableResult
    fileprivate func takeRequest(_ id: Int64) -> (any PendingRequest)? {
        lock.withLock {
            let request = requests.removeValue(forKey: id)
            if request != nil { pendingRequests.add(-1) }
            return request
        }
    }
}

/// Lets a stream produce only as many elements as the host asked for.
final class CreditGate: @unchecked Sendable {
    private let lock = Lock()
    private var credit = 0
    private var cancelled = false
    private var waiter: CheckedContinuation<Void, any Error>?

    func add(_ count: Int) {
        let resumed = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            credit += count
            guard credit > 0, let waiter else { return nil }
            credit -= 1
            self.waiter = nil
            return waiter
        }
        resumed?.resume()
    }

    /// Waits for one credit and uses it. Only one task calls it.
    func take() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let now = lock.withLock { () -> Result<Void, any Error>? in
                    if cancelled { return .failure(CancellationError()) }
                    if credit > 0 {
                        credit -= 1
                        return .success(())
                    }
                    waiter = continuation
                    return nil
                }
                if let now { continuation.resume(with: now) }
            }
        } onCancel: {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                cancelled = true
                defer { waiter = nil }
                return waiter
            }
            waiting?.resume(throwing: CancellationError())
        }
    }
}

// MARK: Host callbacks

/// Moves a value that only one side uses at a time. The generator makes sure that shared objects are Sendable.
struct Transfer<Value>: @unchecked Sendable { let value: Value }

private protocol PendingRequest: Sendable {
    func complete(_ reader: BridgeReader)
    func fail(_ error: any Error)
}

private final class Request<Value>: PendingRequest, @unchecked Sendable {
    private let lock = Lock()
    private let read: (inout BridgeReader) throws -> Value
    private var result: Result<Transfer<Value>, any Error>?
    private var waiter: CheckedContinuation<Transfer<Value>, any Error>?

    init(_ read: @escaping (inout BridgeReader) throws -> Value) { self.read = read }

    func complete(_ reader: BridgeReader) {
        // Always decode: the bytes can own object references, also when nobody waits.
        var reader = reader
        settle(Result { Transfer(value: try readHostReply(&reader, read)) })
    }

    func fail(_ error: any Error) { settle(.failure(error)) }

    private func settle(_ value: Result<Transfer<Value>, any Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Transfer<Value>, any Error>? in
            guard result == nil else { return nil }
            result = value
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: value)
    }

    func wait() async throws -> Transfer<Value> {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready = lock.withLock { () -> Result<Transfer<Value>, any Error>? in
                    if result == nil { waiter = continuation }
                    return result
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            fail(CancellationError())
        }
    }
}

private func readHostReply<Value>(
    _ reader: inout BridgeReader, _ read: (inout BridgeReader) throws -> Value
) throws -> Value {
    guard try reader.fixed(UInt8.self) == 0 else {
        throw BridgeHostError(description: try String.bridgeRead(&reader))
    }
    return try read(&reader)
}

/// A host function that Swift holds. When Swift drops the last reference, the host drops its function too.
public final class BridgeCallback: Sendable {
    private let session: BridgeSession
    private let id: Int64

    init(session: BridgeSession, id: Int64) {
        self.session = session
        self.id = id
    }

    deinit { session.send(.callbackRelease, id) }

    /// `(…) -> Void`: puts the call in the queue and returns.
    public func post(_ write: (inout BridgeWriter) -> Void) {
        var writer = BridgeWriter()
        write(&writer)
        session.send(.callbackEvent, id, writer)
    }

    /// `(…) async throws -> R`: waits until the host replies.
    public func request<Value>(
        _ write: (inout BridgeWriter) -> Void, _ read: @escaping (inout BridgeReader) throws -> Value
    ) async throws -> Value {
        let request = Request(read)
        guard let requestID = session.register(request) else { throw BridgeClosedError() }
        // After a cancellation nobody waits, and the host may never answer.
        defer { session.takeRequest(requestID) }
        var writer = BridgeWriter()
        writer.fixed(requestID)
        write(&writer)
        session.send(.callbackRequest, id, writer)
        return try await request.wait().value
    }

    /// `(…) throws -> R`: runs the host function now, on this thread.
    public func call<Value>(
        _ write: (inout BridgeWriter) -> Void, _ read: (inout BridgeReader) throws -> Value
    ) throws -> Value {
        var writer = BridgeWriter()
        write(&writer)
        guard let block = session.callHost(id, writer.bytes) else {
            writer.discard()
            throw BridgeHostError(description: "the host cannot run synchronous callbacks")
        }
        defer { bridgeFreeBlock(block) }
        var reader = BridgeReader(readBlock(block))
        return try readHostReply(&reader, read)
    }
}

extension BridgeReader {
    public mutating func callback(_ session: UnsafeMutableRawPointer) throws -> BridgeCallback {
        BridgeCallback(session: .borrow(session), id: try fixed(Int64.self))
    }
}
