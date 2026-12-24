import BridgegenCore
import Foundation

let usage = """
    Usage: swift-bridgegen --module NAME --sources DIR --swift-out FILE [options]

      --module NAME        Swift module that contains the exported API
      --sources DIR        folder with the Swift source of the module (repeat for more folders)
      --swift-out FILE     generated Swift thunks; put this file in the module
      --dart-out FILE      generated Dart bindings
      --dart-asset ID      id of the code asset, for example package:my_app/my_app.g.dart
      --ts-out FILE        generated TypeScript bindings for Bun
      --check              write nothing; fail if a generated file is not up to date
    """

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var options: [String: [String]] = [:]
var isCheck = false
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--check": isCheck = true
    case "--module", "--sources", "--swift-out", "--dart-out", "--dart-asset", "--ts-out":
        guard let value = arguments.popFirst() else { fail("\(argument) needs a value\n\n\(usage)", code: 2) }
        options[argument, default: []].append(value)
    default: fail("unknown argument '\(argument)'\n\n\(usage)", code: 2)
    }
}

@MainActor
func required(_ name: String) -> String {
    guard let value = options[name]?.last else { fail("\(name) is missing\n\n\(usage)", code: 2) }
    return value
}

let moduleName = required("--module")
let swiftOut = required("--swift-out")
let folders = options["--sources"] ?? []
if folders.isEmpty { fail("--sources is missing\n\n\(usage)", code: 2) }
if options["--dart-out"] != nil, options["--dart-asset"] == nil { fail("--dart-out needs --dart-asset", code: 2) }

let generatedPath = URL(fileURLWithPath: swiftOut).standardizedFileURL.path
var files: [SourceFile] = []
for folder in folders {
    guard let paths = FileManager.default.enumerator(atPath: folder) else { fail("cannot read \(folder)", code: 1) }
    for case let path as String in paths where path.hasSuffix(".swift") {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(path)
        if url.standardizedFileURL.path == generatedPath { continue }
        do {
            files.append(SourceFile(path: "\(folder)/\(path)", text: try String(contentsOf: url, encoding: .utf8)))
        } catch { fail("cannot read \(url.path): \(error)", code: 1) }
    }
}

let result = parse(module: moduleName, files: files)
for diagnostic in result.diagnostics { FileHandle.standardError.write(Data("\(diagnostic)\n".utf8)) }
if result.hasErrors { exit(1) }

var outputs: [(path: String, text: String)] = [(swiftOut, emitSwift(result.module))]
do {
    if let path = options["--dart-out"]?.last {
        outputs.append((path, try emitDart(result.module, asset: required("--dart-asset"))))
    }
    if let path = options["--ts-out"]?.last { outputs.append((path, try emitTypeScript(result.module))) }
} catch { fail("\(error)", code: 1) }

var outdated = false
for (path, text) in outputs {
    let url = URL(fileURLWithPath: path)
    // An unchanged file keeps its date, so that build tools do not build again.
    if (try? String(contentsOf: url, encoding: .utf8)) == text { continue }
    if isCheck {
        FileHandle.standardError.write(Data("\(path) is not up to date; run swift-bridgegen again\n".utf8))
        outdated = true
        continue
    }
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        print("wrote \(path)")
    } catch { fail("cannot write \(path): \(error)", code: 1) }
}
if outdated { exit(1) }
let module = result.module
print(
    "\(module.name): \(module.functions.count) functions, \(module.structures.count) structs, \(module.enumerations.count) enums, \(module.classes.count) classes"
)
