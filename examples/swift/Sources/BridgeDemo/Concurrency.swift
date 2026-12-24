import SwiftBridge

/// Adds on another thread after some milliseconds.
@BridgeExport
func addLater(_ a: Int, _ b: Int, milliseconds: Int = 1) async throws -> Int {
    try await sleep(milliseconds)
    return a + b
}

@BridgeExport
func echoLater(_ profile: Profile) async -> Profile {
    await Task.yield()
    return profile
}

@BridgeExport
func makeAccount(owner: String) async -> Account { Account(owner: owner, balance: 100) }

/// How often `waitForever` saw a cancellation.
@BridgeExport
func cancelledWaits() async -> Int { await Statistics.shared.cancelledWaits }

/// Ends only when the host cancels it.
@BridgeExport
func waitForever() async throws {
    do {
        while true { try await sleep(1000) }
    } catch {
        await Statistics.shared.addCancelledWait()
        throw error
    }
}

actor Statistics {
    static let shared = Statistics()
    var cancelledWaits = 0
    var stoppedTickers = 0
    var produced = 0
    func addCancelledWait() { cancelledWaits += 1 }
    func addStoppedTicker() { stoppedTickers += 1 }
    func addProduced() { produced += 1 }
    func resetProduced() { produced = 0 }
}

// Streams.

/// Counts to `count`, with a pause between the numbers.
@BridgeExport
func ticks(count: Int, milliseconds: Int = 0) -> AsyncThrowingStream<Int, any Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            for value in 0..<count {
                if milliseconds > 0 { try await sleep(milliseconds) }
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { reason in
            task.cancel()
            if case .cancelled = reason { Task { await Statistics.shared.addStoppedTicker() } }
        }
    }
}

@BridgeExport
func stoppedTickers() async -> Int { await Statistics.shared.stoppedTickers }

/// Sends two values, then throws.
@BridgeExport
func failingStream() async throws -> AsyncThrowingStream<String, any Error> {
    AsyncThrowingStream { continuation in
        continuation.yield("one")
        continuation.yield("two")
        continuation.finish(throwing: BankError.accountClosed)
    }
}

/// Fails before the first value.
@BridgeExport
func brokenStream() throws -> AsyncStream<Int> { throw ValidationError(field: "stream", reasons: []) }

/// Produces each number only when the host wants it. `producedNumbers` tells how many.
@BridgeExport
func numbersOnDemand() async -> AsyncStream<Int> {
    await Statistics.shared.resetProduced()
    let source = NumberSource()
    return AsyncStream { await source.next() }
}

@BridgeExport
func producedNumbers() async -> Int { await Statistics.shared.produced }

private actor NumberSource {
    var value = 0
    func next() async -> Int {
        await Statistics.shared.addProduced()
        defer { value += 1 }
        return value
    }
}

@BridgeExport
func shapeStream() -> AsyncStream<Shape> {
    AsyncStream { continuation in
        continuation.yield(.empty)
        continuation.yield(.circle(center: Point(x: 1, y: 2), radius: 3))
        continuation.finish()
    }
}

@BridgeExport
func accountStream(count: Int) -> AsyncStream<Account> {
    AsyncStream { continuation in
        for index in 0..<count { continuation.yield(Account(owner: "owner \(index)", balance: index)) }
        continuation.finish()
    }
}

// Callbacks.

/// Runs the callback at once, for each value.
@BridgeExport
func mapValues(_ values: [Int], using transform: (Int) throws -> String) throws -> [String] {
    try values.map(transform)
}

/// Reports progress from another thread.
@BridgeExport
func countWithProgress(to count: Int, onProgress: @escaping @Sendable (Int, String) -> Void) async -> Int {
    for value in 1...count {
        onProgress(value, "step \(value)")
        await Task.yield()
    }
    return count
}

/// Asks the host and waits for the answer.
@BridgeExport
func askHost(_ question: String, answer: @escaping @Sendable (String) async throws -> Int) async throws -> Int {
    try await answer(question) * 2
}

/// Asks the host many times at the same time.
@BridgeExport
func askHostInParallel(count: Int, answer: @escaping @Sendable (Int) async throws -> Int) async throws -> Int {
    try await withThrowingTaskGroup(of: Int.self) { group in
        for value in 0..<count { group.addTask { try await answer(value) } }
        return try await group.reduce(0, +)
    }
}

/// Keeps a host function until `removeListener`.
@BridgeExport
final class Notifier: Sendable {
    private let state = State()

    @BridgeExport
    init() {}

    @BridgeExport
    func setListener(_ listener: @escaping @Sendable (String) -> Void) async { await state.set(listener) }

    @BridgeExport
    func removeListener() async { await state.set(nil) }

    @BridgeExport
    func notify(_ message: String) async { await state.listener?(message) }

    private actor State {
        var listener: (@Sendable (String) -> Void)?
        func set(_ listener: (@Sendable (String) -> Void)?) { self.listener = listener }
    }
}

private func sleep(_ milliseconds: Int) async throws {
    try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
}
