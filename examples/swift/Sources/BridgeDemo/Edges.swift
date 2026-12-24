import SwiftBridge

// Cases that went wrong before, or that are easy to get wrong in a new host.

/// Hosts cannot represent `number` if it is `UInt.max`. Then they must still release `account`.
@BridgeExport
struct Ticket {
    var number: UInt
    var account: Account
}

private func unreadable() -> Ticket { Ticket(number: .max, account: Account(owner: "ticket", balance: 1)) }

@BridgeExport
func unreadableTicket() -> Ticket { unreadable() }

@BridgeExport
func unreadableTickets() -> AsyncStream<Ticket> {
    AsyncStream { continuation in
        continuation.yield(unreadable())
        continuation.yield(unreadable())
        continuation.finish()
    }
}

/// Queues an event and the result at the same time.
@BridgeExport
func progressThenAccount(onProgress: @escaping @Sendable (Int, Account) -> Void) async -> Account {
    onProgress(1, Account(owner: "progress", balance: 1))
    onProgress(2, Account(owner: "progress", balance: 2))
    return Account(owner: "result", balance: 3)
}

/// Swift gets an object from the host.
@BridgeExport
func askForAccount(_ answer: @escaping @Sendable () async throws -> Account) async throws -> Int {
    try await answer().balance
}

/// No stored properties.
@BridgeExport
struct Nothing: Hashable {}

@BridgeExport
func echoNothing(_ values: [Nothing]) -> [Nothing] { values }

/// The names are also useful for generated code.
@BridgeExport
struct Names: Hashable {
    var other: Int
    var value: String
    var tag: [Int]
}

@BridgeExport
func echoNames(_ value: Names) -> Names { value }

@BridgeExport
func joinNames(_ w: String, _ s: String, r: String, result: String) -> String { w + s + r + result }

@BridgeExport
func callNames(_ w: Int, _ r: (Int, Int) throws -> Int) throws -> Int { try r(w, 2) }

/// An error that owns an object.
@BridgeExport
struct AccountError: Error {
    var account: Account
}

@BridgeExport
func failWithAccount() async throws {
    throw AccountError(account: Account(owner: "error", balance: 1))
}

/// A synchronous callback that gets an object.
@BridgeExport
func showAccounts(_ count: Int, _ show: (Account) throws -> Bool) throws -> Int {
    var shown = 0
    for value in 0..<count where try show(Account(owner: "shown", balance: value)) { shown += 1 }
    return shown
}

private actor FirstCall {
    private var isFirst = true
    func check() -> Bool {
        defer { isFirst = false }
        return isFirst
    }
}

/// Ignores a cancellation, and fails after it.
@BridgeExport
func stubbornStream() -> AsyncThrowingStream<Int, any Error> {
    let firstCall = FirstCall()
    return AsyncThrowingStream {
        if await firstCall.check() { return 1 }
        await Task.detached { try? await Task.sleep(nanoseconds: 50_000_000) }.value
        throw AccountError(account: Account(owner: "stubborn", balance: 1))
    }
}
