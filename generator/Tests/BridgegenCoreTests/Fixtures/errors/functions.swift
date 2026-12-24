@BridgeExport func generic<T>(_ value: T) {} // error: a generic function
@BridgeExport private func hidden() {} // error: cannot be 'private'
@BridgeExport @MainActor func ui() {} // error: @MainActor declarations cannot be exported
@BridgeExport func variadic(_ values: Int...) {} // error: variadic
@BridgeExport func change(_ value: inout Int) {} // error: 'inout' parameter
@BridgeExport func data() -> Data { fatalError() } // error: use [UInt8]
@BridgeExport func date(_ d: Date) {} // error: timestamp
@BridgeExport func tuple() -> (Int, String) { (1, "") } // error: tuple
@BridgeExport func unknown(_ value: Missing) {} // error: 'Missing' cannot cross the bridge
struct Unmarked {}
extension Unmarked: Equatable {}
@BridgeExport func unmarked(_ value: Unmarked) {} // error: mark it with @BridgeExport
@BridgeExport func nested(_ value: Int??) {} // error: nested optional
@BridgeExport func keys(_ value: [Double: Int]) {} // error: dictionary key must be
@BridgeExport func value(_ f: (Int) -> Int) {} // error: must be 'throws'
@BridgeExport func asyncValue(_ f: @Sendable () async -> Int) async {} // error: must also be 'throws'
@BridgeExport func escaping(_ f: @escaping (Int) throws -> Int) {} // error: non-escaping
@BridgeExport func syncInAsync(_ f: (Int) throws -> Int) async {} // error: use 'async throws'
@BridgeExport func returnsClosure() -> () -> Void { {} } // error: only as a parameter
@BridgeExport func twice() {}
@BridgeExport func twice(_ a: Int) {} // error: already exported
@BridgeExport("not valid") func named() {} // error: not a valid name
@BridgeExport func sameNames(a: Int, _ a: Int) {} // error: two parameters
@BridgeExport func bareStream() -> AsyncStream { fatalError() } // error: needs an element type
@BridgeExport var global = 1 // error: global variable
@BridgeExport protocol P {} // error: a protocol cannot be exported
@BridgeExport typealias T = Int // error: a type alias cannot be exported
#if DEBUG
@BridgeExport func debugOnly() {} // error: inside '#if'
#endif
@BridgeExport func + (a: Unmarked, b: Unmarked) -> Int { 0 } // error: operator
