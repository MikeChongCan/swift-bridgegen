import SwiftParser
import SwiftSyntax

public struct SourceFile {
    public var path: String
    public var text: String
    public init(path: String, text: String) {
        self.path = path
        self.text = text
    }
}

public struct ParseResult {
    public var module: Module
    public var diagnostics: [Diagnostic]
    public var hasErrors: Bool { diagnostics.contains { $0.severity == .error } }
}

let markerName = "BridgeExport"

/// Reads Swift source and builds the model. Every `@BridgeExport` must end up in the model or in an error.
public func parse(module name: String, files: [SourceFile]) -> ParseResult {
    let parser = ModuleParser(name: name, files: files)
    parser.run()
    return ParseResult(
        module: parser.module,
        diagnostics: parser.diagnostics.sorted {
            ($0.location?.file ?? "", $0.location?.line ?? 0, $0.location?.column ?? 0)
                < ($1.location?.file ?? "", $1.location?.line ?? 0, $1.location?.column ?? 0)
        })
}

private final class ModuleParser {
    struct Tree {
        let path: String
        let syntax: SourceFileSyntax
        let converter: SourceLocationConverter
    }

    enum Kind { case structure, enumeration, object }

    var module: Module
    var diagnostics: [Diagnostic] = []
    private var trees: [Tree] = []
    private var converters: [SyntaxIdentifier: Tree] = [:]
    private var kinds: [String: Kind] = [:]
    private var aliases: [String: TypeSyntax] = [:]
    private var activeAliases: Set<String> = []
    private var conformances: [String: Set<String>] = [:]
    /// The cases without a payload of each enum: the only ones that can be a default value.
    private var plainCases: [String: Set<String>] = [:]
    private var handled: Set<SyntaxIdentifier> = []

    init(name: String, files: [SourceFile]) {
        module = Module(name: name)
        for file in files.sorted(by: { $0.path < $1.path }) {
            let syntax = Parser.parse(source: file.text)
            let tree = Tree(
                path: file.path, syntax: syntax,
                converter: SourceLocationConverter(fileName: file.path, tree: syntax))
            trees.append(tree)
            converters[syntax.id] = tree
        }
    }

    // MARK: Diagnostics

    func location(_ node: some SyntaxProtocol) -> SourceLocation {
        let tree = converters[node.root.id]
        let place = tree.map { node.startLocation(converter: $0.converter) }
        return SourceLocation(file: tree?.path ?? "?", line: place?.line ?? 0, column: place?.column ?? 0)
    }

    func error(_ node: some SyntaxProtocol, _ message: String) {
        diagnostics.append(Diagnostic(severity: .error, message: message, location: location(node)))
    }

    func warning(_ node: some SyntaxProtocol, _ message: String) {
        diagnostics.append(Diagnostic(severity: .warning, message: message, location: location(node)))
    }

    // MARK: Passes

    func run() {
        let items = trees.flatMap { tree in
            tree.syntax.statements.compactMap { $0.item.as(DeclSyntax.self) }
        }
        for item in items { collect(item) }
        for item in items { export(item) }
        for tree in trees { reportUnhandledMarkers(tree) }
        checkNames()
        checkSendable()
        module.structures.sort { $0.name < $1.name }
        module.enumerations.sort { $0.name < $1.name }
        module.classes.sort { $0.name < $1.name }
    }

    /// Pass 1: names and conformances, so that the order of declarations and files does not matter.
    private func collect(_ item: DeclSyntax) {
        func add(_ name: TokenSyntax, _ clause: InheritanceClauseSyntax?, _ kind: Kind?, _ attributes: AttributeListSyntax) {
            conform(plain(name), clause)
            guard let kind, marker(attributes) != nil else { return }
            if kinds.updateValue(kind, forKey: plain(name)) != nil {
                error(name, "type '\(plain(name))' is exported twice")
            }
            if reservedTypeNames.contains(plain(name)) {
                error(name, "an exported type cannot have the name '\(plain(name))' of a built-in type")
            }
        }
        if let type = item.as(StructDeclSyntax.self) {
            add(type.name, type.inheritanceClause, .structure, type.attributes)
        } else if let type = item.as(EnumDeclSyntax.self) {
            add(type.name, type.inheritanceClause, .enumeration, type.attributes)
            plainCases[plain(type.name)] = Set(
                type.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }.flatMap(\.elements)
                    .filter { $0.parameterClause == nil }.map { plain($0.name) })
        } else if let type = item.as(ClassDeclSyntax.self) {
            add(type.name, type.inheritanceClause, .object, type.attributes)
        } else if let type = item.as(ActorDeclSyntax.self) {
            add(type.name, type.inheritanceClause, .object, type.attributes)
            conformances[plain(type.name), default: []].insert("Sendable")
        } else if let type = item.as(ProtocolDeclSyntax.self) {
            conform(plain(type.name), type.inheritanceClause)
        } else if let type = item.as(ExtensionDeclSyntax.self) {
            conform(type.extendedType.trimmedDescription, type.inheritanceClause)
        } else if let alias = item.as(TypeAliasDeclSyntax.self), alias.genericParameterClause == nil {
            aliases[plain(alias.name)] = alias.initializer.value
        }
    }

    private func conform(_ name: String, _ clause: InheritanceClauseSyntax?) {
        for item in clause?.inheritedTypes ?? [] {
            conformances[name, default: []].formUnion(names(item.type))
        }
    }

    /// Also through protocols and type aliases of this module.
    private func conforms(_ name: String, to protocols: Set<String>) -> Bool {
        var visited: Set<String> = []
        var open = [name]
        while let next = open.popLast() {
            guard visited.insert(next).inserted else { continue }
            if next != name, protocols.contains(next) { return true }
            open += conformances[next, default: []]
            if let alias = aliases[next] { open += names(alias) }
        }
        return false
    }

    private func isError(_ name: String) -> Bool {
        conforms(name, to: ["Error", "LocalizedError", "CustomNSError"])
    }

    /// The names in `A`, `Swift.A`, `A & B` and `@unchecked A`.
    private func names(_ type: TypeSyntax) -> [String] {
        if let attributed = type.as(AttributedTypeSyntax.self) { return names(attributed.baseType) }
        if let composition = type.as(CompositionTypeSyntax.self) { return composition.elements.flatMap { names($0.type) } }
        let text = type.trimmedDescription
        for prefix in ["Swift.", "\(module.name)."] where text.hasPrefix(prefix) { return [String(text.dropFirst(prefix.count))] }
        return [text]
    }

    /// The name of a raw type, without `Swift.` and aliases.
    private func rawTypeName(_ type: TypeSyntax) -> String {
        var name = names(type).first ?? ""
        var visited: Set<String> = []
        while visited.insert(name).inserted, let alias = aliases[name] { name = names(alias).first ?? "" }
        return name
    }

    /// Pass 2: the exported declarations.
    private func export(_ item: DeclSyntax) {
        if let function = item.as(FunctionDeclSyntax.self), let marker = marker(function.attributes) {
            handled.insert(marker.id)
            if let function = self.function(function, marker, in: nil) { module.functions.append(function) }
        } else if let type = item.as(StructDeclSyntax.self), let marker = marker(type.attributes) {
            handled.insert(marker.id)
            exportStructure(type, marker)
        } else if let type = item.as(EnumDeclSyntax.self), let marker = marker(type.attributes) {
            handled.insert(marker.id)
            exportEnumeration(type, marker)
        } else if let type = item.as(ClassDeclSyntax.self), let marker = marker(type.attributes) {
            handled.insert(marker.id)
            exportClass(type, type.name, type.genericParameterClause, marker, isActor: false)
        } else if let type = item.as(ActorDeclSyntax.self), let marker = marker(type.attributes) {
            handled.insert(marker.id)
            exportClass(type, type.name, type.genericParameterClause, marker, isActor: true)
        }
    }

    private func reportUnhandledMarkers(_ tree: Tree) {
        let visitor = MarkerVisitor(viewMode: .sourceAccurate)
        visitor.walk(tree.syntax)
        for marker in visitor.markers where !handled.contains(marker.id) {
            error(marker, unhandledReason(marker))
        }
    }

    private func unhandledReason(_ marker: AttributeSyntax) -> String {
        var node = marker.parent?.parent
        let target = node
        while let current = node?.parent {
            if current.is(IfConfigDeclSyntax.self) {
                return "@\(markerName) inside '#if' is not supported: the generator does not know which branch is active"
            }
            node = current
        }
        switch target?.kind {
        case .variableDecl where target?.parent?.is(CodeBlockItemSyntax.self) == true:
            return "a global variable cannot be exported; export a function that returns it"
        case .protocolDecl: return "a protocol cannot be exported; use a class, or closures as parameters"
        case .subscriptDecl: return "a subscript cannot be exported; use a method"
        case .typeAliasDecl: return "a type alias cannot be exported; aliases of supported types work without a marker"
        case .structDecl, .enumDecl, .classDecl, .actorDecl:
            return "only top-level types can be exported"
        case .functionDecl, .variableDecl, .initializerDecl:
            return
                "this member is not in an exported class or actor. Structs and enums cross the bridge as plain data, so their members cannot be exported; use a top-level function"
        default: return "@\(markerName) is not supported here"
        }
    }

    // MARK: Markers

    private func marker(_ attributes: AttributeListSyntax) -> AttributeSyntax? {
        attributes.lazy.compactMap { $0.as(AttributeSyntax.self) }.first(where: isMarker)
    }

    /// The name in `@BridgeExport("name")`.
    private func customName(_ marker: AttributeSyntax) -> String? {
        guard case .argumentList(let arguments)? = marker.arguments, let first = arguments.first else { return nil }
        guard let name = literalString(first.expression) else {
            error(first, "the name in @\(markerName) must be a string literal")
            return nil
        }
        guard isIdentifier(name) else {
            error(first, "'\(name)' is not a valid name")
            return nil
        }
        return name
    }

    private func rejectCustomName(_ marker: AttributeSyntax) {
        if customName(marker) != nil { error(marker, "a type cannot get another name; use @\(markerName) without a name") }
    }

    private func checkAccess(_ modifiers: DeclModifierListSyntax) {
        for modifier in modifiers where modifier.detail == nil {
            if modifier.name.tokenKind == .keyword(.private) || modifier.name.tokenKind == .keyword(.fileprivate) {
                error(modifier, "an exported declaration cannot be '\(modifier.name.text)'; the generated code is in another file")
            }
        }
    }

    private func checkGlobalActor(_ attributes: AttributeListSyntax) {
        for attribute in attributes.compactMap({ $0.as(AttributeSyntax.self) }) {
            let name = attribute.attributeName.trimmedDescription
            if name.hasSuffix("Actor") {
                error(
                    attribute,
                    "@\(name) declarations cannot be exported: hosts do not run Swift's main queue on every platform; use an actor")
            }
        }
    }

    private func has(_ keyword: Keyword, _ modifiers: DeclModifierListSyntax) -> Bool {
        modifiers.contains { $0.name.tokenKind == .keyword(keyword) }
    }

    // MARK: Structs

    private func exportStructure(_ type: StructDeclSyntax, _ marker: AttributeSyntax) {
        rejectCustomName(marker)
        checkAccess(type.modifiers)
        checkGlobalActor(type.attributes)
        if let generics = type.genericParameterClause { error(generics, "a generic struct cannot be exported") }
        let name = plain(type.name)
        var fields: [Field] = []
        var fieldTypes: [String] = []
        var initializers: [InitializerDeclSyntax] = []
        for member in type.memberBlock.members {
            if member.decl.is(IfConfigDeclSyntax.self) {
                error(member, "'#if' in an exported struct is not supported")
            }
            if let initializer = member.decl.as(InitializerDeclSyntax.self) { initializers.append(initializer) }
            guard let variable = member.decl.as(VariableDeclSyntax.self),
                !has(.static, variable.modifiers), !has(.class, variable.modifiers)
            else { continue }
            for (binding, annotation) in bindings(variable) {
                if isComputed(binding) { continue }
                guard let property = binding.pattern.as(IdentifierPatternSyntax.self) else {
                    error(binding, "a stored property of an exported struct must have a simple name")
                    continue
                }
                let field = plain(property.identifier)
                if has(.lazy, variable.modifiers) { error(variable, "a lazy property in an exported struct is not supported") }
                for modifier in variable.modifiers
                where modifier.detail == nil && ["private", "fileprivate"].contains(modifier.name.text) {
                    error(
                        variable,
                        "'\(field)' is \(modifier.name.text). An exported struct is copied to the host, so hosts must see every stored property; use a class to hide state")
                }
                for attribute in variable.attributes where attribute.is(AttributeSyntax.self) {
                    error(attribute, "attributes and property wrappers on properties of an exported struct are not supported")
                }
                if variable.bindingSpecifier.tokenKind == .keyword(.let), binding.initializer != nil {
                    error(binding, "'\(field)' is a constant with a value, so a copy cannot set it; make it 'var' or 'static let'")
                }
                guard let annotation else {
                    error(binding, "'\(field)' needs a type annotation; the generator does not infer types")
                    continue
                }
                guard let resolved = resolve(annotation) else { continue }
                fields.append(Field(label: field, type: resolved, documentation: documentation(variable)))
                fieldTypes.append(annotation.trimmedDescription)
            }
        }
        // An initializer in the struct itself removes the memberwise initializer.
        if !initializers.isEmpty, !initializers.contains(where: { isMemberwise($0, fields, fieldTypes) }) {
            let expected = zip(fields, fieldTypes).map { "\($0.label ?? ""): \($1)" }.joined(separator: ", ")
            error(
                initializers[0],
                "the initializers of '\(name)' remove the memberwise initializer that the bridge needs; add 'init(\(expected))' or move them to an extension")
        }
        module.structures.append(
            Structure(
                name: name, fields: fields, isError: isError(name), documentation: documentation(type),
                location: location(type.name)))
    }

    private func isMemberwise(_ initializer: InitializerDeclSyntax, _ fields: [Field], _ types: [String]) -> Bool {
        let signature = initializer.signature
        guard initializer.optionalMark == nil, signature.effectSpecifiers == nil,
            !has(.private, initializer.modifiers), !has(.fileprivate, initializer.modifiers),
            signature.parameterClause.parameters.count == fields.count
        else { return false }
        return zip(signature.parameterClause.parameters, zip(fields, types)).allSatisfy { parameter, field in
            plain(parameter.firstName) == field.0.label && parameter.type.trimmedDescription == field.1
        }
    }

    /// Bindings with their types. In `var x, y: Double` the type belongs to both.
    private func bindings(_ variable: VariableDeclSyntax) -> [(PatternBindingSyntax, TypeSyntax?)] {
        var result: [(PatternBindingSyntax, TypeSyntax?)] = []
        var following: TypeSyntax?
        for binding in variable.bindings.reversed() {
            if let type = binding.typeAnnotation?.type {
                following = type
            } else if binding.initializer != nil {
                following = nil
            }
            result.append((binding, following))
        }
        return result.reversed()
    }

    private func isComputed(_ binding: PatternBindingSyntax) -> Bool {
        switch binding.accessorBlock?.accessors {
        case nil: return false
        case .getter: return true
        case .accessors(let accessors):
            return !accessors.allSatisfy { ["willSet", "didSet"].contains($0.accessorSpecifier.text) }
        }
    }

    // MARK: Enums

    private func exportEnumeration(_ type: EnumDeclSyntax, _ marker: AttributeSyntax) {
        rejectCustomName(marker)
        checkAccess(type.modifiers)
        checkGlobalActor(type.attributes)
        if let generics = type.genericParameterClause { error(generics, "a generic enum cannot be exported") }
        let name = plain(type.name)
        let rawType = type.inheritanceClause?.inheritedTypes.first.map { rawTypeName($0.type) }
        let hasIntegerRaw = rawType.map { integerTypeNames.contains($0) } ?? false
        if let rawType, ["Double", "Float", "Character"].contains(rawType) {
            warning(type.name, "raw values of type \(rawType) are not visible to hosts")
        }
        var cases: [EnumCase] = []
        var nextRaw: Int64 = 0
        for member in type.memberBlock.members {
            if member.decl.is(IfConfigDeclSyntax.self) { error(member, "'#if' in an exported enum is not supported") }
            guard let declaration = member.decl.as(EnumCaseDeclSyntax.self) else { continue }
            for element in declaration.elements {
                let caseName = plain(element.name)
                var raw: RawValue?
                if hasIntegerRaw {
                    if let value = element.rawValue?.value {
                        if let number = integerLiteral(value).flatMap({ Int64($0) }) {
                            nextRaw = number
                        } else {
                            error(value, "the raw value must be an integer literal that fits in Int64")
                        }
                    }
                    raw = .integer(nextRaw)
                    nextRaw &+= 1
                } else if rawType == "String" {
                    if let value = element.rawValue?.value {
                        if let text = literalString(value) {
                            raw = .string(text)
                        } else {
                            error(value, "the raw value must be a plain string literal")
                        }
                    } else {
                        raw = .string(caseName)
                    }
                }
                var payload: [Field] = []
                for parameter in element.parameterClause?.parameters ?? [] {
                    if parameter.defaultValue != nil {
                        warning(parameter, "the default value of an enum payload is not visible to hosts")
                    }
                    let label = parameter.firstName.map(plain)
                    if let resolved = resolve(parameter.type) {
                        payload.append(Field(label: label == "_" ? nil : label, type: resolved))
                    }
                }
                cases.append(
                    EnumCase(name: caseName, payload: payload, rawValue: raw, documentation: documentation(declaration)))
            }
        }
        if cases.isEmpty { error(type.name, "an exported enum needs at least one case") }
        module.enumerations.append(
            Enumeration(
                name: name, cases: cases, isError: isError(name), documentation: documentation(type),
                location: location(type.name)))
    }

    // MARK: Classes and actors

    private struct Owner {
        let name: String
        let isActor: Bool
    }

    private func exportClass(
        _ type: some DeclGroupSyntax, _ nameToken: TokenSyntax, _ generics: GenericParameterClauseSyntax?,
        _ marker: AttributeSyntax, isActor: Bool
    ) {
        rejectCustomName(marker)
        checkAccess(type.modifiers)
        checkGlobalActor(type.attributes)
        if let generics { error(generics, "a generic class cannot be exported") }
        let name = plain(nameToken)
        if isError(name) { error(nameToken, "an exported error must be a struct or an enum, not a class") }
        if let parent = conformances[name]?.sorted().first(where: { kinds[$0] == .object }) {
            error(nameToken, "'\(name)' inherits from the exported class '\(parent)'; inheritance between exported classes is not supported")
        }
        let owner = Owner(name: name, isActor: isActor)
        var result = Class(
            name: name, isActor: isActor, initializers: [], methods: [], properties: [],
            documentation: documentation(type), location: location(nameToken))
        var blocks = [type.memberBlock]
        for tree in trees {
            for statement in tree.syntax.statements {
                if let declaration = statement.item.as(ExtensionDeclSyntax.self),
                    declaration.extendedType.trimmedDescription == name
                {
                    checkGlobalActor(declaration.attributes)
                    // Members without an access level have the one of the extension.
                    let exports = declaration.memberBlock.members.contains {
                        guard let attributes = $0.decl.asProtocol(WithAttributesSyntax.self)?.attributes else { return false }
                        return self.marker(attributes) != nil
                    }
                    if exports { checkAccess(declaration.modifiers) }
                    blocks.append(declaration.memberBlock)
                }
            }
        }
        for member in blocks.flatMap(\.members) {
            if let function = member.decl.as(FunctionDeclSyntax.self), let marker = self.marker(function.attributes) {
                handled.insert(marker.id)
                if let method = self.function(function, marker, in: owner) { result.methods.append(method) }
            } else if let initializer = member.decl.as(InitializerDeclSyntax.self),
                let marker = self.marker(initializer.attributes)
            {
                handled.insert(marker.id)
                if let function = self.initializer(initializer, marker, in: owner) { result.initializers.append(function) }
            } else if let variable = member.decl.as(VariableDeclSyntax.self), let marker = self.marker(variable.attributes) {
                handled.insert(marker.id)
                result.properties += properties(variable, marker, in: owner)
            }
        }
        module.classes.append(result)
    }

    private func properties(_ variable: VariableDeclSyntax, _ marker: AttributeSyntax, in owner: Owner) -> [Property] {
        checkAccess(variable.modifiers)
        checkGlobalActor(variable.attributes)
        let custom = customName(marker)
        if custom != nil, variable.bindings.count > 1 { error(marker, "one name for more than one property") }
        let isStatic = has(.static, variable.modifiers) || has(.class, variable.modifiers)
        let isIsolated = owner.isActor && !isStatic && !has(.nonisolated, variable.modifiers)
        var result: [Property] = []
        for (binding, annotation) in bindings(variable) {
            guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
                error(binding, "an exported property must have a simple name")
                continue
            }
            let swiftName = plain(pattern.identifier)
            guard let annotation else {
                error(binding, "'\(swiftName)' needs a type annotation; the generator does not infer types")
                continue
            }
            guard let type = resolve(annotation) else { continue }
            var isSettable = variable.bindingSpecifier.tokenKind == .keyword(.var)
            if isComputed(binding) {
                isSettable = false
                if case .accessors(let accessors)? = binding.accessorBlock?.accessors {
                    for accessor in accessors {
                        if let effects = accessor.effectSpecifiers {
                            error(effects, "a property with 'async' or 'throws' cannot be exported; use a method")
                        }
                        if ["set", "_modify"].contains(accessor.accessorSpecifier.text) { isSettable = true }
                    }
                }
            }
            // `private(set)` and the like: hosts only read. An actor property can be set only from inside.
            if variable.modifiers.contains(where: {
                $0.detail != nil && ["private", "fileprivate"].contains($0.name.text)
            }) || isIsolated {
                isSettable = false
            }
            let name = custom ?? swiftName
            func accessor(_ prefix: String, _ parameters: [Parameter], _ result: TypeRef) -> Function {
                Function(
                    kind: isStatic ? .staticMethod : .method, swiftName: swiftName, name: name,
                    symbol: "\(module.symbolPrefix)_\(owner.name)_\(prefix)_\(name)", parameters: parameters, result: result,
                    style: isIsolated ? .async : .sync, isAsyncInSwift: isIsolated, canThrow: false,
                    documentation: [], location: location(binding))
            }
            let value = Parameter(label: nil, name: "value", type: .value(type), defaultValue: nil)
            result.append(
                Property(
                    swiftName: swiftName, name: name, type: type, isStatic: isStatic,
                    getter: accessor("get", [], type), setter: isSettable ? accessor("set", [value], .void) : nil,
                    documentation: documentation(variable)))
        }
        return result
    }

    private func initializer(_ declaration: InitializerDeclSyntax, _ marker: AttributeSyntax, in owner: Owner) -> Function? {
        checkAccess(declaration.modifiers)
        checkGlobalActor(declaration.attributes)
        if let mark = declaration.optionalMark { error(mark, "a failable initializer cannot be exported; make it 'throws'") }
        if let generics = declaration.genericParameterClause { error(generics, "a generic initializer cannot be exported") }
        let effects = declaration.signature.effectSpecifiers
        if let async = effects?.asyncSpecifier {
            error(async, "an async initializer cannot be exported; export a function that returns '\(owner.name)'")
        }
        let name = customName(marker) ?? "init"
        guard let parameters = parameters(declaration.signature.parameterClause, style: .sync) else {
            return nil
        }
        return Function(
            kind: .initializer, swiftName: owner.name, name: name,
            symbol: "\(module.symbolPrefix)_\(owner.name)_\(name)", parameters: parameters, result: .object(owner.name),
            style: .sync, isAsyncInSwift: false, canThrow: effects?.throwsClause != nil,
            documentation: documentation(declaration), location: location(declaration.initKeyword))
    }

    // MARK: Functions

    private func function(_ declaration: FunctionDeclSyntax, _ marker: AttributeSyntax, in owner: Owner?) -> Function? {
        checkAccess(declaration.modifiers)
        checkGlobalActor(declaration.attributes)
        let swiftName = plain(declaration.name)
        if case .identifier = declaration.name.tokenKind {} else if declaration.name.text != "`\(swiftName)`" {
            error(declaration.name, "an operator cannot be exported")
            return nil
        }
        if let generics = declaration.genericParameterClause { error(generics, "a generic function cannot be exported") }
        let isStatic = has(.static, declaration.modifiers) || has(.class, declaration.modifiers)
        let isIsolated = owner?.isActor == true && !isStatic && !has(.nonisolated, declaration.modifiers)
        let effects = declaration.signature.effectSpecifiers
        let isAsync = effects?.asyncSpecifier != nil || isIsolated
        guard let (result, isStream) = resultType(declaration.signature.returnClause?.type) else { return nil }
        let style: CallStyle = isStream ? .stream : isAsync ? .async : .sync
        guard let parameters = parameters(declaration.signature.parameterClause, style: style) else { return nil }
        let name = customName(marker) ?? swiftName
        let scope = owner.map { "\($0.name)_" } ?? ""
        return Function(
            kind: owner == nil ? .free : isStatic ? .staticMethod : .method, swiftName: swiftName, name: name,
            symbol: "\(module.symbolPrefix)_\(scope)\(name)", parameters: parameters, result: result, style: style,
            isAsyncInSwift: isAsync, canThrow: effects?.throwsClause != nil, documentation: documentation(declaration),
            location: location(declaration.name))
    }

    private func parameters(_ clause: FunctionParameterClauseSyntax, style: CallStyle) -> [Parameter]? {
        var result: [Parameter] = []
        var isValid = true
        for parameter in clause.parameters {
            if let ellipsis = parameter.ellipsis {
                error(ellipsis, "a variadic parameter is not supported; use an array")
                isValid = false
                continue
            }
            let label = plain(parameter.firstName) == "_" ? nil : plain(parameter.firstName)
            let internalName = parameter.secondName.map(plain) ?? label
            guard let type = parameterType(parameter.type, style: style) else {
                isValid = false
                continue
            }
            var defaultValue: DefaultValue?
            if let expression = parameter.defaultValue?.value {
                defaultValue = literal(expression, type)
                if defaultValue == nil {
                    warning(expression, "this default value is not a simple literal or an enum case, so hosts must always pass '\(label ?? internalName ?? "_")'")
                } else if label == nil {
                    defaultValue = nil
                    warning(expression, "a parameter without a label cannot have a default value in hosts, so they must always pass it")
                }
            }
            result.append(
                Parameter(
                    label: label, name: label ?? (internalName == "_" ? nil : internalName) ?? "argument\(result.count)",
                    type: type, defaultValue: defaultValue))
        }
        for (index, parameter) in result.enumerated() where result[..<index].contains(where: { $0.name == parameter.name }) {
            error(clause, "two parameters have the name '\(parameter.name)' in hosts; change one label or name")
            isValid = false
        }
        return isValid ? result : nil
    }

    private func parameterType(_ syntax: TypeSyntax, style: CallStyle) -> ParameterType? {
        var type = syntax
        var isEscaping = false
        var isSendable = false
        if let attributed = type.as(AttributedTypeSyntax.self) {
            for specifier in attributed.specifiers {
                let text = specifier.trimmedDescription
                if ["inout", "isolated"].contains(text) {
                    error(specifier, "an '\(text)' parameter is not supported")
                    return nil
                }
            }
            for attribute in attributed.attributes {
                switch attribute.trimmedDescription {
                case "@escaping": isEscaping = true
                case "@Sendable": isSendable = true
                default:
                    error(attribute, "'\(attribute.trimmedDescription)' on a parameter type is not supported")
                    return nil
                }
            }
            type = attributed.baseType
        }
        if let alias = type.as(IdentifierTypeSyntax.self), let target = aliases[alias.name.text] {
            let base = target.as(AttributedTypeSyntax.self)?.baseType ?? target
            if base.is(FunctionTypeSyntax.self) {
                error(syntax, "a type alias of a function type is not supported; write the function type here")
                return nil
            }
        }
        guard let function = type.as(FunctionTypeSyntax.self) else {
            return resolve(type).map(ParameterType.value)
        }
        return callback(function, isEscaping: isEscaping, isSendable: isSendable, style: style).map(ParameterType.callback)
    }

    private func callback(_ type: FunctionTypeSyntax, isEscaping: Bool, isSendable: Bool, style: CallStyle) -> Callback? {
        var parameters: [TypeRef] = []
        for parameter in type.parameters {
            guard parameter.ellipsis == nil, parameter.inoutKeyword == nil else {
                error(parameter, "'inout' and variadic parameters of a callback are not supported")
                return nil
            }
            guard let resolved = resolve(parameter.type) else { return nil }
            parameters.append(resolved)
        }
        guard let result = resolveResult(type.returnClause.type) else { return nil }
        let isAsync = type.effectSpecifiers?.asyncSpecifier != nil
        if let thrown = type.effectSpecifiers?.throwsClause?.type {
            error(thrown, "a callback with typed throws is not supported; use plain 'throws'")
            return nil
        }
        let canThrow = type.effectSpecifiers?.throwsClause != nil
        switch (isAsync, canThrow) {
        case (false, false):
            guard result == .void else {
                error(type, "a callback that returns a value must be 'throws' (or 'async throws'), because host code can fail")
                return nil
            }
            return Callback(style: .event, parameters: parameters, result: .void)
        case (true, false):
            error(type, "an 'async' callback must also be 'throws', because host code can fail")
            return nil
        case (true, true): return Callback(style: .request, parameters: parameters, result: result)
        case (false, true):
            guard !isEscaping, !isSendable, style == .sync else {
                error(
                    type,
                    "a synchronous callback that throws or returns a value works only as a non-escaping, non-Sendable parameter of a synchronous function; use 'async throws'")
                return nil
            }
            return Callback(style: .synchronous, parameters: parameters, result: result)
        }
    }

    // MARK: Types

    private func resultType(_ syntax: TypeSyntax?) -> (TypeRef, isStream: Bool)? {
        guard let syntax else { return (.void, false) }
        var type = syntax
        if let some = type.as(SomeOrAnyTypeSyntax.self), some.someOrAnySpecifier.tokenKind == .keyword(.some) {
            type = some.constraint
        }
        if let name = type.as(IdentifierTypeSyntax.self),
            ["AsyncStream", "AsyncThrowingStream", "AsyncSequence"].contains(name.name.text)
        {
            guard case .type(let element)? = name.genericArgumentClause?.arguments.first?.argument else {
                error(syntax, "the stream needs an element type, for example AsyncStream<Int>")
                return nil
            }
            guard let resolved = resolve(element) else { return nil }
            return (resolved, true)
        }
        return resolveResult(syntax).map { ($0, false) }
    }

    private func resolveResult(_ type: TypeSyntax) -> TypeRef? {
        if type.trimmedDescription == "Void" || type.trimmedDescription == "()" { return .void }
        return resolve(type)
    }

    private func resolve(_ syntax: TypeSyntax) -> TypeRef? {
        if let optional = syntax.as(OptionalTypeSyntax.self) { return makeOptional(optional.wrappedType, syntax) }
        if let array = syntax.as(ArrayTypeSyntax.self) { return resolve(array.element).map(makeArray) }
        if let dictionary = syntax.as(DictionaryTypeSyntax.self) {
            return makeDictionary(dictionary.key, dictionary.value)
        }
        if let tuple = syntax.as(TupleTypeSyntax.self) {
            if tuple.elements.count == 1, let only = tuple.elements.first, only.firstName == nil {
                return resolve(only.type)
            }
            error(syntax, "a tuple is not supported; use an exported struct")
            return nil
        }
        if let function = syntax.as(FunctionTypeSyntax.self) {
            error(function, "a closure is supported only as a parameter, not in other types")
            return nil
        }
        if let member = syntax.as(MemberTypeSyntax.self) {
            let base = member.baseType.trimmedDescription
            if base == "Swift" || base == module.name {
                return resolveName(member.name.text, member.genericArgumentClause, syntax)
            }
            return unsupported(syntax)
        }
        if let name = syntax.as(IdentifierTypeSyntax.self) {
            return resolveName(plain(name.name), name.genericArgumentClause, syntax)
        }
        return unsupported(syntax)
    }

    private func resolveName(_ name: String, _ generics: GenericArgumentClauseSyntax?, _ syntax: TypeSyntax) -> TypeRef? {
        let arguments = (generics?.arguments ?? []).compactMap { argument -> TypeSyntax? in
            if case .type(let type) = argument.argument { type } else { nil }
        }
        switch (name, arguments.count) {
        case ("Optional", 1): return makeOptional(arguments[0], syntax)
        case ("Array", 1): return resolve(arguments[0]).map(makeArray)
        case ("Set", 1):
            guard let element = resolve(arguments[0]), checkKey(element, arguments[0], "set element") else { return nil }
            return .set(element)
        case ("Dictionary", 2): return makeDictionary(arguments[0], arguments[1])
        case ("String", 0): return .string
        case (_, 0):
            if let scalar = Scalar(rawValue: name) { return .scalar(scalar) }
            switch kinds[name] {
            case .structure: return .structure(name)
            case .enumeration: return .enumeration(name)
            case .object: return .object(name)
            case nil: break
            }
            if let alias = aliases[name] {
                guard activeAliases.insert(name).inserted else { return unsupported(syntax) }
                defer { activeAliases.remove(name) }
                return resolve(alias)
            }
            return unsupported(syntax)
        default: return unsupported(syntax)
        }
    }

    private func makeArray(_ element: TypeRef) -> TypeRef {
        element == .scalar(.uint8) ? .bytes : .array(element)
    }

    private func makeOptional(_ wrapped: TypeSyntax, _ syntax: TypeSyntax) -> TypeRef? {
        guard let type = resolve(wrapped) else { return nil }
        if case .optional = type {
            error(syntax, "a nested optional is not supported: hosts have only one null")
            return nil
        }
        return .optional(type)
    }

    private func makeDictionary(_ key: TypeSyntax, _ value: TypeSyntax) -> TypeRef? {
        guard let keyType = resolve(key), let valueType = resolve(value), checkKey(keyType, key, "dictionary key") else {
            return nil
        }
        return .dictionary(keyType, valueType)
    }

    /// Hosts compare other types by identity, so lookups would silently fail.
    private func checkKey(_ type: TypeRef, _ syntax: TypeSyntax, _ role: String) -> Bool {
        switch type {
        case .string: return true
        case .scalar(let scalar) where scalar != .double && scalar != .float: return true
        default:
            error(syntax, "a \(role) must be String, Bool or an integer")
            return false
        }
    }

    private func unsupported(_ syntax: TypeSyntax) -> TypeRef? {
        let text = syntax.trimmedDescription
        let hint: String
        switch text {
        case "Data", "Foundation.Data": hint = "; use [UInt8]"
        case "Date", "Foundation.Date": hint = "; use a Double or Int64 timestamp"
        case "URL", "UUID", "Foundation.URL", "Foundation.UUID", "Substring", "Character": hint = "; use String"
        case "Any", "AnyObject", "Self", "Never": hint = ""
        default:
            hint = conformances[text] != nil ? "; mark it with @\(markerName)" : "; it is not an exported type of this module"
        }
        error(syntax, "type '\(text)' cannot cross the bridge\(hint)")
        return nil
    }

    // MARK: Literals

    private func literal(_ expression: ExprSyntax, _ parameter: ParameterType) -> DefaultValue? {
        guard case .value(var type) = parameter else { return nil }
        if expression.is(NilLiteralExprSyntax.self) { return .null }
        var isOptional = false
        if case .optional(let wrapped) = type { (type, isOptional) = (wrapped, true) }
        let isFloating = type == .scalar(.double) || type == .scalar(.float)
        if let value = expression.as(BooleanLiteralExprSyntax.self) {
            return .bool(value.literal.tokenKind == .keyword(.true))
        }
        if let text = literalString(expression) { return type == .string ? .string(text) : nil }
        if expression.as(ArrayExprSyntax.self)?.elements.isEmpty == true {
            switch type {
            case .array, .set, .bytes: return .emptyArray
            default: return nil
            }
        }
        if case .colon? = expression.as(DictionaryExprSyntax.self)?.content { return .emptyDictionary }
        if let member = expression.as(MemberAccessExprSyntax.self), case .enumeration(let name) = type,
            member.base == nil || member.base?.trimmedDescription == name
        {
            let element = plain(member.declName.baseName)
            // For Swift, `.none` is the nil of the optional, not a case.
            if isOptional, member.base == nil, element == "none" { return .null }
            // Everything else can be a static property.
            return plainCases[name, default: []].contains(element) ? .enumCase(element) : nil
        }
        if let value = integerLiteral(expression) { return isFloating ? .floating("\(value).0") : .integer(value) }
        let (sign, number) = splitSign(expression)
        let digits = number.trimmedDescription.replacing("_", with: "")
        if number.is(FloatLiteralExprSyntax.self), isFloating, !digits.hasPrefix("0x") { return .floating(sign + digits) }
        return nil
    }

    private func splitSign(_ expression: ExprSyntax) -> (String, ExprSyntax) {
        guard let prefix = expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-" else {
            return ("", expression)
        }
        return ("-", prefix.expression)
    }

    /// The decimal text of an integer literal in any notation.
    private func integerLiteral(_ expression: ExprSyntax) -> String? {
        let (sign, number) = splitSign(expression)
        guard number.is(IntegerLiteralExprSyntax.self) else { return nil }
        return parseInteger(number.trimmedDescription.replacing("_", with: "")).map { "\($0 == 0 ? "" : sign)\($0)" }
    }

    private func parseInteger(_ text: String) -> UInt64? {
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where text.hasPrefix(prefix) {
            return UInt64(text.dropFirst(2), radix: radix)
        }
        return UInt64(text)
    }

    private func literalString(_ expression: some ExprSyntaxProtocol) -> String? {
        expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue
    }

    // MARK: Documentation

    private func documentation(_ node: some SyntaxProtocol) -> [String] {
        node.leadingTrivia.compactMap { piece in
            guard case .docLineComment(let text) = piece else { return nil }
            let line = text.dropFirst(3)
            return String(line.hasPrefix(" ") ? line.dropFirst() : line)
        }
    }

    // MARK: Checks over the complete module

    private func fail(_ location: SourceLocation, _ message: String) {
        diagnostics.append(Diagnostic(severity: .error, message: message, location: location))
    }

    /// Checks that hold for every host. Emitters check the names of their language.
    private func checkNames() {
        func check(_ name: String, _ location: SourceLocation) {
            if !isIdentifier(name) {
                fail(location, "the name '\(name)' has characters that not every host accepts; use ASCII letters, digits and '_'")
            } else if name == "Self" {
                fail(location, "a declaration with the name 'Self' hides the type 'Self' in the generated code; rename it")
            } else if name.hasPrefix(reservedPrefix) {
                fail(location, "names that start with '\(reservedPrefix)' are for generated code")
            }
        }
        var symbols: [String: SourceLocation?] = [:]
        for name in runtimeFunctions { symbols["\(module.symbolPrefix)__\(name)"] = .some(nil) }
        for function in module.allFunctions {
            check(function.name, function.location)
            check(function.swiftName, function.location)
            for parameter in function.parameters { check(parameter.name, function.location) }
            for symbol in function.symbols {
                switch symbols.updateValue(function.location, forKey: symbol) {
                case nil: continue
                case .some(nil):
                    fail(function.location, "'\(function.name)' would have the same C symbol as the bridge itself; use @\(markerName)(\"otherName\")")
                case .some(let first?):
                    fail(
                        function.location,
                        "'\(function.name)' is already exported at \(first.file):\(first.line), or has the same C symbol '\(symbol)'. Hosts have no overloads; use @\(markerName)(\"otherName\")")
                }
                break
            }
        }
        for type in module.structures {
            check(type.name, type.location)
            for field in type.fields {
                let name = field.label ?? "_"
                check(name, type.location)
                if kinds[name] != nil {
                    fail(type.location, "the property '\(name)' hides the type '\(name)' in the generated code; rename it")
                }
            }
        }
        for type in module.enumerations {
            check(type.name, type.location)
            var cases: Set<String> = []
            for element in type.cases {
                check(element.name, type.location)
                if !cases.insert(element.name).inserted {
                    fail(type.location, "'\(type.name)' has two cases with the name '\(element.name)'; hosts tell cases apart by name")
                }
                let names = element.payload.indices.map(element.payloadName)
                for name in names { check(name, type.location) }
                if Set(names).count != names.count {
                    fail(type.location, "case '\(element.name)' has two payload values with the same name in hosts (\(names.joined(separator: ", ")))")
                }
            }
        }
        for type in module.classes {
            check(type.name, type.location)
            let members =
                (type.methods + type.initializers.filter { $0.name != "init" }).map { ($0.name, $0.location) }
                + type.properties.map { ($0.name, $0.getter.location) }
            var seen: Set<String> = []
            for (name, location) in members {
                if !seen.insert(name).inserted {
                    fail(location, "'\(type.name)' exports two members with the name '\(name)'; use @\(markerName)(\"otherName\")")
                }
                if reservedMemberNames.contains(name) { fail(location, "a member cannot have the name '\(name)'; Swift or the generated code uses it") }
            }
        }
    }

    /// Calls that run in a task can use an object at the same time as the host thread.
    private func checkSendable() {
        func check(_ function: Function, _ types: [TypeRef]) {
            for name in types.reduce(into: Set<String>(), { objects(in: $1, &$0) }).sorted()
            where !conforms(name, to: ["Sendable"]) {
                fail(
                    function.location,
                    "'\(function.name)' runs in a Swift task and uses the class '\(name)', which other threads can use at the same time; make '\(name)' Sendable or an actor")
            }
        }
        for function in module.allFunctions {
            var types: [TypeRef] = []
            if function.style != .sync {
                types.append(function.result)
                for case .value(let type) in function.parameters.map(\.type) { types.append(type) }
            }
            for callback in function.callbacks where callback.style != .synchronous {
                types += callback.parameters + [callback.result]
            }
            check(function, types)
        }
        for type in module.classes {
            for method in type.methods where method.kind == .method && method.style != .sync {
                check(method, [.object(type.name)])
            }
        }
    }

    private func objects(in type: TypeRef, _ found: inout Set<String>, _ visited: Set<String> = []) {
        switch type {
        case .object(let name): found.insert(name)
        case .structure(let name) where !visited.contains(name):
            for field in module.structures.first(where: { $0.name == name })?.fields ?? [] {
                objects(in: field.type, &found, visited.union([name]))
            }
        case .enumeration(let name) where !visited.contains(name):
            for field in module.enumeration(name)?.cases.flatMap(\.payload) ?? [] {
                objects(in: field.type, &found, visited.union([name]))
            }
        default: for child in type.children { objects(in: child, &found, visited) }
        }
    }
}

// MARK: Helpers

private let integerTypeNames: Set<String> = [
    "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
]

private let reservedTypeNames: Set<String> = Set(Scalar.allCases.map(\.rawValue)).union([
    "String", "Array", "Dictionary", "Set", "Optional", "Void", "AsyncStream", "AsyncThrowingStream", "AsyncSequence",
    // The generated Swift code uses these.
    "Error", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64", "Double", "Float",
    "UnsafePointer", "UnsafeMutablePointer", "UnsafeMutableRawPointer", "SwiftBridge", "BridgeCallback", "BridgeCodable",
    "BridgeCodecError", "BridgeErrorWriter", "BridgeObject", "BridgeReader", "BridgeSession", "BridgeSignal",
    "BridgeSyncCallback", "BridgeWriter",
]).union(swiftKeywords).union(reservedMemberNames)

/// Members that the runtime adds to exported types, and names that Swift does not accept after a dot.
private let reservedMemberNames: Set<String> = ["bridgeBorrow", "bridgeRead", "bridgeWrite", "Protocol", "Type", "self"]

private func isMarker(_ attribute: AttributeSyntax) -> Bool {
    let name = attribute.attributeName.trimmedDescription
    return name == markerName || name == "SwiftBridge.\(markerName)"
}

private func plain(_ token: TokenSyntax) -> String { token.text.replacing("`", with: "") }

private final class MarkerVisitor: SyntaxVisitor {
    var markers: [AttributeSyntax] = []
    override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
        if isMarker(node) { markers.append(node) }
        return .visitChildren
    }
}
