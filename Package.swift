// swift-tools-version: 6.2
import CompilerPluginSupport
import PackageDescription

// The runtime that an app links. It has no dependencies. The generator is a separate package in `generator/`,
// so that an app never builds swift-syntax.
let package = Package(
    name: "swift-bridgegen",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        .library(name: "SwiftBridge", targets: ["SwiftBridge"])
    ],
    targets: [
        .macro(name: "SwiftBridgeMacros"),
        .target(name: "SwiftBridge", dependencies: ["SwiftBridgeMacros"]),
        .testTarget(name: "SwiftBridgeTests", dependencies: ["SwiftBridge"]),
    ]
)
