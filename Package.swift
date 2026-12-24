// swift-tools-version: 6.2
import CompilerPluginSupport
import PackageDescription

// With `--static-swift-stdlib` on Windows, the Swift runtime does not name all the libraries that it uses.
let windows: [LinkerSetting] = [
    "dispatch", "BlocksRuntime", "mincore", "winmm", "shlwapi", "advapi32",
].map { .linkedLibrary($0, .when(platforms: [.windows])) }

// The runtime that an app links. It has no dependencies. The generator is a separate package in `generator/`,
// so that an app never builds swift-syntax.
let package = Package(
    name: "swift-bridgegen",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        .library(name: "SwiftBridge", targets: ["SwiftBridge"])
    ],
    targets: [
        .macro(name: "SwiftBridgeMacros", linkerSettings: windows),
        .target(name: "SwiftBridge", dependencies: ["SwiftBridgeMacros"], linkerSettings: windows),
        .testTarget(name: "SwiftBridgeTests", dependencies: ["SwiftBridge"]),
    ]
)
