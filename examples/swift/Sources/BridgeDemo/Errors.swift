import SwiftBridge

@BridgeExport
enum BankError: Error {
    case insufficientFunds(needed: Int, available: Int)
    case accountClosed
}

@BridgeExport
struct ValidationError: Error {
    var field: String
    var reasons: [String]
}

@BridgeExport
enum PlainError: Error { case first, second }

/// Not exported, so hosts get a general exception.
struct HiddenError: Error, CustomStringConvertible {
    var description: String { "a hidden problem" }
}

@BridgeExport
func withdraw(_ amount: Int, from balance: Int) throws(BankError) -> Int {
    guard balance >= 0 else { throw .accountClosed }
    guard amount <= balance else { throw .insufficientFunds(needed: amount, available: balance) }
    return balance - amount
}

/// Throws the error with this name.
@BridgeExport
func fail(with kind: String) throws {
    switch kind {
    case "validation": throw ValidationError(field: "email", reasons: ["empty", "no @"])
    case "plain": throw PlainError.second
    case "hidden": throw HiddenError()
    case "cancelled": throw CancellationError()
    default: break
    }
}

@BridgeExport
func failLater(with kind: String) async throws -> Int {
    await Task.yield()
    try fail(with: kind)
    return 1
}
