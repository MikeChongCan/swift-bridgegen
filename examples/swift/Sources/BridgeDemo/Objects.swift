import SwiftBridge

/// A class. Hosts hold a reference to the Swift object.
@BridgeExport
final class Counter {
    @BridgeExport
    var value: Int

    @BridgeExport
    var label: String?

    /// Hosts can only read it.
    @BridgeExport
    private(set) var changes: Int = 0

    @BridgeExport
    static var defaultStep: Int { 5 }

    @BridgeExport
    init(start: Int = 0) { value = start }

    @BridgeExport("parsing")
    init(text: String) throws {
        guard let number = Int(text) else { throw ValidationError(field: "text", reasons: ["not a number"]) }
        value = number
    }

    @BridgeExport
    func increment(by step: Int = 1) -> Int {
        value += step
        changes += 1
        return value
    }

    @BridgeExport
    func describe() -> String { "\(label ?? "counter")=\(value)" }

    @BridgeExport
    func merge(_ others: [Counter]) { value += others.map(\.value).reduce(0, +) }

    /// Returns the same object.
    @BridgeExport
    func itself() -> Counter { self }

    @BridgeExport
    static func pair() -> [Counter] { [Counter(start: 1), Counter(start: 2)] }

    /// Not exported.
    func reset() { value = 0 }
}

@BridgeExport
struct CounterBox {
    var counter: Counter
    var backup: Counter?
}

@BridgeExport
func openBox(_ box: CounterBox) -> Int { box.counter.value + (box.backup?.value ?? 0) }

@BridgeExport
func makeBox(_ value: Int) -> CounterBox { CounterBox(counter: Counter(start: value), backup: nil) }

/// An actor. All calls are asynchronous in hosts.
@BridgeExport
actor Account {
    @BridgeExport
    private(set) var balance: Int

    @BridgeExport
    nonisolated let owner: String

    @BridgeExport
    init(owner: String, balance: Int) {
        self.owner = owner
        self.balance = balance
    }

    @BridgeExport
    func deposit(_ amount: Int) -> Int {
        balance += amount
        return balance
    }

    @BridgeExport
    func withdraw(_ amount: Int) throws -> Int {
        balance = try BridgeDemo.withdraw(amount, from: balance)
        return balance
    }

    @BridgeExport
    func transfer(_ amount: Int, to other: Account) async throws {
        _ = try withdraw(amount)
        _ = await other.deposit(amount)
    }

    /// Counts down from the balance.
    @BridgeExport
    func countdown() -> AsyncStream<Int> {
        let start = balance
        return AsyncStream { continuation in
            for value in stride(from: start, through: 0, by: -1) { continuation.yield(value) }
            continuation.finish()
        }
    }
}
