import Foundation
import Testing

@testable import BridgegenCore

// Tries to break the generator: every odd name in every position, and odd shapes of declarations. For each input, a host
// either gives a diagnostic or code. Then `compile-odd-inputs.sh` compiles all the code. It sets ODD_INPUTS_OUT.

private let names = """
    a b c n s w r v f f0 p0 a0 x x_ _x __x _ _1 id result value value0 other index tag pointer object call session slots
    bytes length reader writer arguments target error errors library current description cases options context payload kind
    message signal readHelper writeHelper casesPlain loadOdd closeOdd open close drain retain free alloc _open _retain
    sbg_x sbg_result cancellation dispose _dispose isDisposed isSameObject adopt attach toJSON then swiftPointer pointerFor
    hashCode _hashCode hashCode_ runtimeType toString noSuchMethod values rawValue hashValue init_ prototype constructor
    __proto__ name caller valueOf hasOwnProperty then_ class default default_ in is as if for while switch case return
    func var let struct enum import public private static throw throws try catch where do else guard repeat nil true false
    void null undefined NaN Infinity eval function delete typeof instanceof new with yield await async sync of on show hide
    late required dynamic external get set factory part operator covariant mixin extends implements interface abstract
    export final const assert rethrow super num int bool double float string number boolean any unknown never symbol bigint
    override print identical deepEquals debugger package globalThis JSON Object Function Future FutureOr Stream Iterable List
    Map Record Never Null Symbol Promise Error Date RegExp Uint8List Uint8Array BigInt Pointer ByteData Duration DateTime
    Exception Enum StateError ArgumentError RangeError TypeError Iterator Comparable Zone Completer Timer Reader Writer
    Library SwiftObject SwiftException SwiftDebug swiftDebug CancellationToken CallOptions Transport BridgeReader
    BridgeSession BridgeWriter BridgeObject BridgeCallback bridgeRead bridgeWrite Type Self Any Odd Swift SwiftBridge
    PlainRawValue ObjectException FailException é 名 naïve
    """.split(whereSeparator: \.isWhitespace).map(String.init)

/// `NAME` is the odd name (as an identifier), `ID` a different number for each name.
private let positions: [(name: String, code: String)] = [
    ("function", "@BridgeExport func NAME(_ a: Int, text: String) -> String { fatalError() }"),
    ("direct function", "@BridgeExport func NAME(_ a: Int) -> Int { fatalError() }"),
    ("stream function", "@BridgeExport func NAME() -> AsyncStream<Helper> { fatalError() }"),
    ("parameter", "@BridgeExport func funcID(_ NAME: String, _ h: [Helper?]) -> String { fatalError() }"),
    ("direct parameter", "@BridgeExport func funcID(_ NAME: Int, _ z: Bool) -> Int { fatalError() }"),
    ("label", "@BridgeExport func funcID(NAME: Int = 1, text: Plain = .one) throws -> Int { fatalError() }"),
    ("async parameter", "@BridgeExport func funcID(_ NAME: Helper, o: Object1?) async throws -> Object1? { fatalError() }"),
    ("async label", "@BridgeExport func funcID(NAME: [String: Helper]) async -> [String: Helper] { fatalError() }"),
    ("callback", "@BridgeExport func funcID(_ NAME: (Int, Helper) throws -> Helper, z: Int) throws { }"),
    ("event callback", "@BridgeExport func funcID(NAME: @escaping @Sendable (Object1, String) -> Void) { }"),
    ("request callback", "@BridgeExport func funcID(_ NAME: @escaping @Sendable (Plain) async throws -> Object1) async { }"),
    ("struct", "@BridgeExport struct NAME { var x: Int; var next: [NAME] }\n@BridgeExport func funcID(_ a: NAME?) -> [NAME] { [] }"),
    ("enum", "@BridgeExport enum NAME: String { case one, two }\n@BridgeExport func funcID(_ a: NAME = .two) -> [NAME] { [] }"),
    (
        "payload enum",
        "@BridgeExport indirect enum NAME { case one(NAME, n: Int), two }\n@BridgeExport func funcID(_ a: NAME) -> [NAME] { [] }"
    ),
    (
        "class",
        "@BridgeExport final class NAME: Sendable { @BridgeExport init() {}\n@BridgeExport func me() -> NAME { self } }\n@BridgeExport func funcID(_ a: [NAME]) async -> NAME? { nil }"
    ),
    ("error", "@BridgeExport struct NAME: Error { var x: Int }"),
    ("field", "@BridgeExport struct SID: Hashable { var NAME: Int; var second: [Helper] }"),
    ("field with an object", "@BridgeExport struct SID { var NAME: Object1; var second: Plain }"),
    ("case", "@BridgeExport enum EID { case NAME, second }\n@BridgeExport func funcID(_ a: EID = .NAME) {}"),
    ("raw case", "@BridgeExport enum EID: Int { case NAME = 7, second }"),
    ("payload case", "@BridgeExport enum EID { case NAME(Int, Helper), second }"),
    ("payload label", "@BridgeExport enum EID { case first(NAME: Helper, Int), second(NAME: [Int]) }"),
    ("method", "@BridgeExport final class CID { @BridgeExport func NAME(_ a: String) -> CID { self } }"),
    ("direct method", "@BridgeExport final class CID { @BridgeExport func NAME(_ a: Int) -> Int { a } }"),
    ("static method", "@BridgeExport final class CID { @BridgeExport static func NAME(_ a: Int) -> Int { a } }"),
    ("method parameter", "@BridgeExport final class CID { @BridgeExport func m(_ NAME: Int, _ z: String) -> Int { fatalError() } }"),
    ("direct method parameter", "@BridgeExport final class CID { @BridgeExport func m(NAME: Int) -> Int { fatalError() } }"),
    ("property", "@BridgeExport final class CID { @BridgeExport var NAME: Int = 1 }"),
    ("text property", "@BridgeExport final class CID { @BridgeExport var NAME: String = \"\" }"),
    ("static property", "@BridgeExport final class CID { @BridgeExport static var NAME: Int { 1 } }"),
    ("named initializer", "@BridgeExport final class CID { @BridgeExport(\"RAW\") init(_ a: Int) {} }"),
    ("custom name", "@BridgeExport(\"RAW\") func funcID(_ a: Int) -> Int { fatalError() }"),
]

private let helpers = """
    @BridgeExport struct Helper: Hashable { var x: Int; var plain: Plain }
    @BridgeExport enum Plain: String { case one, two }
    @BridgeExport final class Object1: Sendable {}
    @BridgeExport enum Fail: Error { case bad(Int) }

    """

/// Single modules that must work.
private let shapes: [(name: String, code: String)] = [
    ("nothing", "@BridgeExport struct Empty: Hashable {}\n@BridgeExport func f(_ a: [Empty]) -> [Empty?] { [] }"),
    ("empty module", ""),
    (
        "manyParameters",
        "@BridgeExport func f(\((0..<33).map { "_ a\($0): Int" }.joined(separator: ", "))) -> Int { 0 }\n@BridgeExport func g(\((0..<32).map { "_ a\($0): Int" }.joined(separator: ", "))) -> Int { 0 }"
    ),
    (
        "rawValues",
        "typealias Raw = Swift.Int64\n@BridgeExport enum A: Raw { case low = -9223372036854775808, hex = 0x1F, next, bits = 0b11, big = 9_223_372_036_854_775_807 }\n@BridgeExport enum B: Swift.String { case a, b = \"x$\\n\\\"\" }\n@BridgeExport func f(_ a: A) -> B { .a }"
    ),
    (
        "defaults",
        """
        @BridgeExport enum E { case none, some, last }
        @BridgeExport func f(a: UInt64 = 18446744073709551615, b: UInt64 = 0, c: E? = .none, d: E = .none, e: Set<Int> = [], f: [UInt8] = [], g: Int64 = 9223372036854775807, h: Double = -1, i: Float = 1e3, j: Int? = nil, k: [String: Int] = [:], l: String = "$x \\u{1F600} \\\\", m: Int? = 3, n: Bool = false, o: Double? = 1.5, q: Set<String>? = [], r: [String: Int]? = [:], s: [Int]? = [], p: Int64 = -9223372036854775808) {}
        """
    ),
    (
        "conformances",
        """
        protocol Failure1: Swift.Error {}
        protocol Shared: Sendable, AnyObject {}
        typealias Alias = Swift.Error & Sendable
        @BridgeExport struct A: Failure1 { var x: Int }
        @BridgeExport enum B: Alias { case one }
        @BridgeExport final class C: Shared { @BridgeExport func f() async throws -> C { self } }
        """
    ),
    ("errorWithObject", "@BridgeExport actor Store {}\n@BridgeExport struct StoreError: Error { var store: Store; var all: [Store?] }"),
    (
        "helperNames",
        "@BridgeExport struct Profile { var x: Int }\n@BridgeExport enum Color { case red }\n@BridgeExport func readProfile() -> Profile { fatalError() }\n@BridgeExport func writeProfile(_ p: Profile) {}\n@BridgeExport func casesColor(_ c: Color) {}"
    ),
    (
        "nesting",
        """
        @BridgeExport struct T: Hashable { var children: [T]; var maybe: [[Int?]?]?; var map: [String: [Int: [String: T?]]] }
        @BridgeExport indirect enum Tree { case leaf, node(Tree, T?, [Tree]) }
        @BridgeExport func f(_ t: Tree, _ s: Set<Int8>, _ m: [Bool: Tree]) -> [UInt64: T]? { nil }
        """
    ),
    (
        "access",
        "@BridgeExport struct A { var x: Int }\n@BridgeExport public struct B { public private(set) var x: Int }\n@BridgeExport package enum C { case a }\n@BridgeExport struct D { fileprivate(set) var x: Int }\n@BridgeExport public final class F { @BridgeExport var a: A { A(x: 1) } }"
    ),
    (
        "memberAndType",
        "@BridgeExport struct Point { var point: Int }\n@BridgeExport final class Line { @BridgeExport func point(_ point: Point) -> Point { point }\n@BridgeExport var line: Line { self } }"
    ),
]

/// Single modules that must give a diagnostic for every host that is named.
private let rejected: [(hosts: Swift.Set<Host>, code: String)] = [
    ([.dart], "@BridgeExport func f(a: UInt64? = 1) {}"),
    ([.dart], "@BridgeExport func f(a: [UInt8]? = []) {}"),
    ([.dart, .typeScript], "@BridgeExport func f(a: UInt = 10_000_000_000_000_000_000) {}"),
    ([.typeScript], "@BridgeExport func f(a: Int = 9007199254740993) {}"),
    ([.dart, .typeScript], "@BridgeExport enum E { case pair(Int, value0: String) }"),
    ([.dart, .typeScript], "@BridgeExport final class W { @BridgeExport(\"foo\") init() {}\n@BridgeExport var foo: Int = 0 }"),
    ([.dart, .typeScript], "@BridgeExport final class W { @BridgeExport(\"dispose\") init() {} }"),
    ([.dart], "@BridgeExport struct S { var _id: Int; var id: Int }"),
    ([.dart, .typeScript], "@BridgeExport func `default`() {}\n@BridgeExport func default_() {}"),
    ([.dart, .typeScript], "@BridgeExport enum E { case a(Int), a(String) }"),
    ([.dart, .typeScript], "@BridgeExport class K {}\nprivate extension K { @BridgeExport func f() {} }"),
    ([.typeScript], "@BridgeExport enum E: String { case a }\n@BridgeExport struct ERawValue { var x: Int }"),
    ([.typeScript], "@BridgeExport struct E: Error { var x: Int }\n@BridgeExport struct EException { var x: Int }"),
    ([.typeScript], "@BridgeExport func loadOdd() {}"),
    ([.dart, .typeScript], "@BridgeExport func f() {}\n@BridgeExport func f__slots() {}\n@BridgeExport func _open() {}"),
]

private enum Host: String, CaseIterable { case dart, typeScript }

private func parse(_ code: String) -> Module? {
    let result = BridgegenCore.parse(module: "Odd", files: [SourceFile(path: "a.swift", text: code)])
    return result.diagnostics.contains { $0.severity == .error } ? nil : result.module
}

/// The code for a host, or nil if there is a diagnostic.
private func emit(_ module: Module, _ host: Host) -> String? {
    switch host {
    case .dart: try? emitDart(module, asset: "package:odd/odd.dart")
    case .typeScript: try? emitTypeScript(module)
    }
}

/// Generates one module from many inputs. Inputs that are fine alone can collide, so it splits them until they fit.
private func combine(_ inputs: [String], _ name: String, _ generate: (Module) -> String?, _ write: (String, String, String) throws -> Void) throws {
    guard !inputs.isEmpty else { return }
    let code = inputs.joined(separator: "\n") + "\n" + helpers
    if let text = parse(code).flatMap(generate) { return try write(name, code, text) }
    try #require(inputs.count > 1, "accepted alone, but not in its module: \(inputs)")
    try combine(Array(inputs[..<(inputs.count / 2)]), name + "0", generate, write)
    try combine(Array(inputs[(inputs.count / 2)...]), name + "1", generate, write)
}

private func writeSwift(_ inputs: [String], _ name: String) throws {
    guard let output else { return }
    try combine(inputs, name, emitSwift) { name, code, text in
        let folder = output.appendingPathComponent("swift/\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The attribute only marks declarations. Without it, the compiler does not need the plugin.
        let plain = code.replacing(#/@BridgeExport(\("[^"]*"\))?/#, with: "")
        try plain.write(to: folder.appendingPathComponent("Input.swift"), atomically: true, encoding: .utf8)
        try text.write(to: folder.appendingPathComponent("Output.swift"), atomically: true, encoding: .utf8)
    }
}

private func writeHost(_ inputs: [String], _ host: Host, _ name: String) throws {
    try combine(inputs, name, { emit($0, host) }) { name, _, text in
        let file = host == .dart ? "dart/lib/\(name.lowercased()).dart" : "typescript/\(name).ts"
        try output.map { try text.write(to: $0.appendingPathComponent(file), atomically: true, encoding: .utf8) }
    }
}

private func identifier(_ name: String) -> String { swiftKeywords.contains(name) ? "`\(name)`" : name }

private let output: URL? = try? ProcessInfo.processInfo.environment["ODD_INPUTS_OUT"].map { path in
    let folder = URL(fileURLWithPath: path)
    for name in ["swift", "dart/lib", "typescript"] {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    return folder
}

@Test(arguments: positions.indices)
func oddNames(position: Int) throws {
    let (name, template) = positions[position]
    let inputs = names.enumerated().map { index, name in
        template.replacing("NAME", with: identifier(name)).replacing("RAW", with: name).replacing("ID", with: "\(index)")
    }
    let fileName = name.replacing(" ", with: "_")
    let modules = inputs.compactMap { input in parse(input + "\n" + helpers).map { (input, $0) } }
    try writeSwift(modules.map(\.0), fileName)
    for host in Host.allCases {
        let accepted = modules.filter { emit($0.1, host) != nil }.map(\.0)
        // Most of these names are normal words. A generator that rejects them all would also pass the compilers.
        #expect(accepted.count > names.count / 3, "\(name): \(host) accepts only \(accepted.count) of \(names.count)")
        try writeHost(accepted, host, fileName)
    }
}

@Test(arguments: shapes.indices)
func oddShapes(index: Int) throws {
    let name = "shape_" + shapes[index].name.replacing(" ", with: "_")
    try writeSwift([shapes[index].code], name)
    for host in Host.allCases { try writeHost([shapes[index].code], host, name) }
}

@Test(arguments: rejected.indices)
func oddInputsWithDiagnostics(index: Int) {
    let (hosts, code) = rejected[index]
    for host in Host.allCases { #expect((parse(code).flatMap { emit($0, host) } == nil) == hosts.contains(host), "\(host): \(code)") }
}
