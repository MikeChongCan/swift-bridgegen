import SwiftBridge

/// Adds.
/// Two lines.
@BridgeExport
public func add(_ a: Int, _ b: Int) -> Int { a + b }

@BridgeExport("addDoubles")
func add(_ a: Double, _ b: Double) -> Double { a + b }

@BridgeExport
func `switch`(for: String, to value: Color = .red, count: Int = 0x10, ratio: Double = 2, text: String = "a\"$\n", list: [Int] = [], bytes: [UInt8] = [], none: Int? = nil) throws -> [String: Point?] { [:] }

@BridgeExport
func load(_ id: ID) async throws(LoadError) -> Item? { nil }

@BridgeExport
func watch() -> AsyncStream<[Item]> { fatalError() }

@BridgeExport
func each(_ values: [Int], _ body: (Int, String) throws -> Bool) rethrows {}

@BridgeExport
func listen(_ onEvent: @escaping @Sendable (Shape) -> Void, ask: @escaping @Sendable () async throws -> Void) async {}

typealias ID = Swift.String

@BridgeExport
struct Point: Hashable { var x, y: Double }

@BridgeExport
struct Item {
    /// The name.
    let name: String
    var data: [UInt8]
    var tags: Set<String>
    var parent: [Item]
    static let empty = 0
    var length: Int { 0 }
    var watched: Int { didSet {} }
    init(name: String, data: [UInt8], tags: Set<String>, parent: [Item], watched: Int) { fatalError() }
}

@BridgeExport
enum Color: Int { case red = 1, green, blue = 7 }

@BridgeExport
indirect enum Shape {
    case circle(radius: Double)
    case pair(Shape, Shape)
    case `default`
}

@BridgeExport
enum LoadError { case missing(ID), busy }
extension LoadError: Error {}

@BridgeExport
final class Store: @unchecked Sendable {
    @BridgeExport init() {}
    @BridgeExport("named") init(name: String) throws {}
    @BridgeExport var size: Int32 = 0
    @BridgeExport private(set) var title: String = ""
    @BridgeExport static func shared() -> Store { Store() }
    func hidden() {}
}

extension Store {
    @BridgeExport
    func save(_ item: Item) async {}
}

@BridgeExport
actor Worker {
    @BridgeExport var state: Color = .red
    @BridgeExport nonisolated func id() -> UInt64 { 0 }
    @BridgeExport func run() {}
}
