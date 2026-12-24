/// Marks a declaration for `swift-bridgegen`.
///
/// Mark functions, structs, enums, classes and actors. In a class or actor, mark each member to export.
/// `name` replaces the name that hosts see. Use it for overloads and for a second initializer.
@attached(peer)
public macro BridgeExport(_ name: String? = nil) =
    #externalMacro(module: "SwiftBridgeMacros", type: "BridgeExportMacro")
