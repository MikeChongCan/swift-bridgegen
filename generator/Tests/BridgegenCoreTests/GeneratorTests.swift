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
