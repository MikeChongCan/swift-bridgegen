// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BridgeDemo",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        // Hosts load the library at run time, so it must be dynamic.
        .library(name: "BridgeDemo", type: .dynamic, targets: ["BridgeDemo"])
    ],
    dependencies: [
        .package(name: "swift-bridgegen", path: "../..")
    ],
    targets: [
        .target(name: "BridgeDemo", dependencies: [.product(name: "SwiftBridge", package: "swift-bridgegen")])
    ]
)
