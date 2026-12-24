// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-bridgegen-tool",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "swift-bridgegen", targets: ["swift-bridgegen"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "604.0.0")
    ],
    targets: [
        .target(
            name: "BridgegenCore",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
            ]),
        .executableTarget(name: "swift-bridgegen", dependencies: ["BridgegenCore"]),
        .testTarget(name: "BridgegenCoreTests", dependencies: ["BridgegenCore"], exclude: ["Fixtures", "Golden"]),
    ]
)
