import Foundation
import Testing

@testable import BridgegenCore

private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

private func source(_ path: String) throws -> SourceFile {
    SourceFile(path: path, text: try String(contentsOf: folder.appendingPathComponent("Fixtures/\(path)"), encoding: .utf8))
}

/// Compares with a file in Golden/. Set UPDATE_GOLDEN=1 to write the files again, then read the diff.
private func expectGolden(_ text: String, _ name: String) throws {
    let url = folder.appendingPathComponent("Golden/\(name)")
    if ProcessInfo.processInfo.environment["UPDATE_GOLDEN"] != nil {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    let golden = try String(contentsOf: url, encoding: .utf8)
    guard text != golden else { return }
    let lines = zip(text.split(separator: "\n"), golden.split(separator: "\n"))
    let difference = lines.first { $0 != $1 }
    Issue.record("\(name) is different. New: \(difference?.0 ?? "(length)") Golden: \(difference?.1 ?? "(length)")")
}

private func api() throws -> Module {
    let result = parse(module: "Api", files: [try source("api.swift")])
    #expect(result.diagnostics.isEmpty, "\(result.diagnostics)")
    return result.module
}

@Test func swiftGolden() throws { try expectGolden(emitSwift(api()), "Api.g.swift.txt") }
@Test func dartGolden() throws { try expectGolden(emitDart(api(), asset: "package:api/api.g.dart"), "api.g.dart.txt") }
@Test func typeScriptGolden() throws { try expectGolden(emitTypeScript(api()), "api.g.ts.txt") }

/// Each line with `// error: text` must give exactly one error with this text. No other line can give one.
@Test(arguments: ["errors/functions.swift", "errors/types.swift"])
func diagnostics(path: String) throws {
    let file = try source(path)
    let errors = parse(module: "Api", files: [file]).diagnostics.filter { $0.severity == .error }
    var byLine = Dictionary(grouping: errors) { $0.location?.line ?? 0 }
    for (index, line) in file.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let found = byLine.removeValue(forKey: index + 1) ?? []
        let parts = line.components(separatedBy: "// error: ")
        if parts.count == 2 {
            #expect(found.count == 1 && found[0].message.contains(parts[1]), "line \(index + 1): \(line)\nfound: \(found)")
        } else {
            #expect(found.isEmpty, "line \(index + 1): \(line)\nfound: \(found)")
        }
        #expect(found.allSatisfy { $0.location?.file == path })
    }
    #expect(byLine.isEmpty)
}

@Test func namesThatHostsCannotUse() throws {
    func module(_ text: String) -> Module { parse(module: "Api", files: [SourceFile(path: "a.swift", text: text)]).module }
    #expect(throws: Diagnostic.self) { try emitDart(module("@BridgeExport struct Future { var x: Int }"), asset: "a") }
    #expect(throws: Diagnostic.self) { try emitTypeScript(module("@BridgeExport struct Promise { var x: Int }")) }
    let member = module("@BridgeExport final class A { @BridgeExport func dispose() {} }")
    #expect(throws: Diagnostic.self) { try emitDart(member, asset: "a") }
    #expect(throws: Diagnostic.self) { try emitTypeScript(member) }
    let subclass = module(
        "@BridgeExport enum Shape { case circle(Int) }\n@BridgeExport struct ShapeCircle { var x: Int }")
    #expect(throws: Diagnostic.self) { try emitDart(subclass, asset: "a") }
    #expect(throws: Diagnostic.self) { try emitTypeScript(module("@BridgeExport enum E { case a(kind: Int) }")) }
}

@Test func interfaceHashChangesWithTheInterface() {
    func hash(_ text: String) -> UInt64 { parse(module: "A", files: [SourceFile(path: "a.swift", text: text)]).module.interfaceHash }
    let base = hash("@BridgeExport struct P { var x: Int; var y: Int }")
    #expect(base == hash("@BridgeExport struct P {\n var x, y: Int }"))
    #expect(base != hash("@BridgeExport struct P { var y: Int; var x: Int }"))
    #expect(base != hash("@BridgeExport struct P { var x: Int; var y: Int32 }"))
}

@Test func theOrderOfFilesDoesNotMatter() throws {
    let a = SourceFile(path: "a.swift", text: "@BridgeExport func f(_ p: P) {}")
    let b = SourceFile(path: "b.swift", text: "@BridgeExport struct P { var x: Int }")
    #expect(emitSwift(parse(module: "A", files: [a, b]).module) == emitSwift(parse(module: "A", files: [b, a]).module))
}

/// Bindings contain names, orders and default values. If one of them changes, old bindings must not load.
@Test func interfaceHashChangesWithTheBindings() {
    let texts = [
        "@BridgeExport func f(a: Int, b: Int) {}", "@BridgeExport func f(b: Int, a: Int) {}",
        "@BridgeExport func f(_ a: Int, b: Int) {}", "@BridgeExport func f(a: Int, b: Int = 1) {}",
        "@BridgeExport func f(a: Int, b: Int = 2) {}", "@BridgeExport enum E: Int { case a = 1 }",
        "@BridgeExport enum E: Int { case a = 2 }",
    ]
    let hashes = texts.map { parse(module: "A", files: [SourceFile(path: "a.swift", text: $0)]).module.interfaceHash }
    #expect(Set(hashes).count == texts.count)
}

/// Dart loads the library at the first use, and only then compares the versions.
@Test func directCallsInDartCheckTheLibrary() throws {
    let text = try emitDart(api(), asset: "a")
    let add = try #require(text.range(of: "int add(int a, int b) {\n  _$library.check();"))
    #expect(!add.isEmpty)
}

@Test func defaultValuesThatAreNotCases() {
    func value(_ text: String) -> DefaultValue? {
        let text = "@BridgeExport enum Mode { case fast, none; static let normal = Mode.fast }\n@BridgeExport func f(\(text)) {}"
        let result = parse(module: "A", files: [SourceFile(path: "a.swift", text: text)])
        return result.module.functions[0].parameters[0].defaultValue
    }
    #expect(value("a: Mode = .fast") == .enumCase("fast"))
    #expect(value("a: Mode = .normal") == nil)
    #expect(value("a: Mode? = .normal") == nil)
    #expect(value("a: Mode? = .none") == .null)
    #expect(value("a: Mode = .none") == .enumCase("none"))
}

@Test func longParameterListsAreNotDirect() {
    func isDirect(_ count: Int, _ head: String, _ tail: String) -> Bool {
        let parameters = (0..<count).map { "_ a\($0): Int" }.joined(separator: ", ")
        let text = "\(head)@BridgeExport func f(\(parameters)) {}\(tail)"
        return parse(module: "A", files: [SourceFile(path: "a.swift", text: text)]).module.allFunctions[0].isDirect
    }
    #expect(isDirect(32, "", ""))
    #expect(!isDirect(33, "", ""))
    // The object also needs a slot.
    #expect(isDirect(31, "@BridgeExport class C { ", " }"))
    #expect(!isDirect(32, "@BridgeExport class C { ", " }"))
}
