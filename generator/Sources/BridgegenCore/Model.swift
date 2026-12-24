// The language-neutral model. Emitters read only this, never Swift syntax.

public struct SourceLocation: Hashable, Sendable {
    public var file: String
    public var line: Int
    public var column: Int
}

public struct Diagnostic: Error, CustomStringConvertible, Sendable {
    public enum Severity: String, Sendable { case error, warning }
    public var severity: Severity
    public var message: String
    public var location: SourceLocation?

    public var description: String {
        let place = location.map { "\($0.file):\($0.line):\($0.column): " } ?? ""
        return "\(place)\(severity.rawValue): \(message)"
    }
}

public enum Scalar: String, Hashable, Sendable, CaseIterable {
    case bool = "Bool"
    case int = "Int"
    case int8 = "Int8"
    case int16 = "Int16"
    case int32 = "Int32"
    case int64 = "Int64"
    case uint = "UInt"
    case uint8 = "UInt8"
    case uint16 = "UInt16"
    case uint32 = "UInt32"
    case uint64 = "UInt64"
    case float = "Float"
    case double = "Double"
}

public indirect enum TypeRef: Hashable, Sendable {
    case void
    case scalar(Scalar)
    case string
    case bytes
    case optional(TypeRef)
    case array(TypeRef)
    case set(TypeRef)
    case dictionary(TypeRef, TypeRef)
    case structure(String)
    case enumeration(String)
    case object(String)

    /// The Swift spelling. It is also the canonical spelling in the interface hash.
    public var swift: String {
        switch self {
        case .void: return "Void"
        case .scalar(let scalar): return scalar.rawValue
        case .string: return "String"
        case .bytes: return "[UInt8]"
        case .optional(let wrapped): return "\(wrapped.swift)?"
        case .array(let element): return "[\(element.swift)]"
        case .set(let element): return "Set<\(element.swift)>"
        case .dictionary(let key, let value): return "[\(key.swift): \(value.swift)]"
        case .structure(let name), .enumeration(let name), .object(let name): return name
        }
    }

    var children: [TypeRef] {
        switch self {
        case .optional(let type), .array(let type), .set(let type): return [type]
        case .dictionary(let key, let value): return [key, value]
        default: return []
        }
    }
}

/// How Swift can use a host function.
public enum CallbackStyle: String, Hashable, Sendable {
    /// `(…) -> Void`: Swift does not wait.
    case event
    /// `(…) async throws -> R`: Swift waits for the reply without blocking a thread.
    case request
    /// `(…) throws -> R`, not escaping: runs during a synchronous call, on the thread of the caller.
    case synchronous
}

public struct Callback: Hashable, Sendable {
    public var style: CallbackStyle
    public var parameters: [TypeRef]
    public var result: TypeRef
}

public enum ParameterType: Hashable, Sendable {
    case value(TypeRef)
    case callback(Callback)
}

public enum DefaultValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(String)
    case floating(String)
    case string(String)
    case emptyArray
    case emptyDictionary
    case enumCase(String)
}

public struct Parameter: Sendable {
    /// The Swift argument label, or nil for `_`.
    public var label: String?
    /// The name for hosts: the label, or the internal name if there is no label.
    public var name: String
    public var type: ParameterType
    public var defaultValue: DefaultValue?
}

public enum CallStyle: String, Sendable { case sync, async, stream }

public enum FunctionKind: Sendable { case free, method, staticMethod, initializer }

public struct Function: Sendable {
    public var kind: FunctionKind
    public var swiftName: String
    public var name: String
    public var symbol: String
    public var parameters: [Parameter]
    /// For a stream: the element type.
    public var result: TypeRef
    public var style: CallStyle
    public var isAsyncInSwift: Bool
    public var canThrow: Bool
    public var documentation: [String]
    public var location: SourceLocation

    public var callbacks: [Callback] {
        parameters.compactMap { if case .callback(let callback) = $0.type { callback } else { nil } }
    }

    /// True if arguments and result are plain numbers, so that the thunk needs no buffer.
    public var isDirect: Bool {
        guard style == .sync, !canThrow, kind != .initializer else { return false }
        guard parameters.count + (kind == .method ? 1 : 0) <= maximumSlots else { return false }
        return Function.isDirect(result) && parameters.allSatisfy {
            if case .value(let type) = $0.type { type != .void && Function.isDirect(type) } else { false }
        }
    }

    /// All C symbols of the function. The slots variant is for hosts that cannot call every C signature.
    public var symbols: [String] { isDirect ? [symbol, slotsSymbol] : [symbol] }
    public var slotsSymbol: String { "\(symbol)__slots" }

    static func isDirect(_ type: TypeRef) -> Bool {
        switch type {
        case .void: return true
        // Hosts disagree on unsigned 64-bit integers, so those use the codec.
        case .scalar(let scalar): return scalar != .uint && scalar != .uint64
        default: return false
        }
    }
}

public struct Property: Sendable {
    public var swiftName: String
    public var name: String
    public var type: TypeRef
    public var isStatic: Bool
    public var getter: Function
    public var setter: Function?
    public var documentation: [String]
}

public struct Field: Sendable {
    /// Nil only for an enum payload without a label.
    public var label: String?
    public var type: TypeRef
    public var documentation: [String] = []
}

public struct Structure: Sendable {
    public var name: String
    public var fields: [Field]
    public var isError: Bool
    public var documentation: [String]
    public var location: SourceLocation
}

public enum RawValue: Hashable, Sendable {
    case integer(Int64)
    case string(String)
}

public struct EnumCase: Sendable {
    public var name: String
    public var payload: [Field]
    public var rawValue: RawValue?
    public var documentation: [String]

    /// The name of a payload value in hosts: its label, or `value`, or `value0`, `value1` …
    public func payloadName(_ index: Int) -> String {
        payload[index].label ?? (payload.count == 1 ? "value" : "value\(index)")
    }
}

public struct Enumeration: Sendable {
    public var name: String
    public var cases: [EnumCase]
    public var isError: Bool
    public var documentation: [String]
    public var location: SourceLocation

    public var hasPayload: Bool { cases.contains { !$0.payload.isEmpty } }
}

public struct Class: Sendable {
    public var name: String
    public var isActor: Bool
    public var initializers: [Function]
    public var methods: [Function]
    public var properties: [Property]
    public var documentation: [String]
    public var location: SourceLocation
}

public struct Module: Sendable {
    public var name: String
    public var functions: [Function] = []
    public var structures: [Structure] = []
    public var enumerations: [Enumeration] = []
    public var classes: [Class] = []

    public enum ErrorType: Sendable {
        case structure(Structure)
        case enumeration(Enumeration)
        public var name: String {
            switch self {
            case .structure(let type): return type.name
            case .enumeration(let type): return type.name
            }
        }
        public var type: TypeRef {
            switch self {
            case .structure(let type): return .structure(type.name)
            case .enumeration(let type): return .enumeration(type.name)
            }
        }
    }

    /// The position in this list is the error index in the ABI.
    public var errors: [ErrorType] {
        let all =
            structures.filter(\.isError).map(ErrorType.structure)
            + enumerations.filter(\.isError).map(ErrorType.enumeration)
        return all.sorted { $0.name < $1.name }
    }

    public func enumeration(_ name: String) -> Enumeration? { enumerations.first { $0.name == name } }

    public var allFunctions: [Function] {
        functions
            + classes.flatMap { type in
                type.initializers + type.methods
                    + type.properties.flatMap { [$0.getter] + ($0.setter.map { [$0] } ?? []) }
            }
    }

    public var symbolPrefix: String { "sbg_\(name)" }

    /// A hash of everything that both sides must agree on. Hosts compare it when they load the library.
    public var interfaceHash: UInt64 {
        var lines = ["abi \(abiVersion)", "module \(name)"]
        for type in structures {
            lines.append("struct \(type.name) \(type.fields.map { "\($0.label ?? "_"):\($0.type.swift)" })")
        }
        for type in enumerations {
            let cases = type.cases.map { element in
                "\(element.name)\(element.payload.map { "\($0.label ?? "_"):\($0.type.swift)" })=\(element.rawValue.map { "\($0)" } ?? "")"
            }
            lines.append("enum \(type.name) \(cases)")
        }
        lines.append("errors \(errors.map(\.name))")
        for function in allFunctions {
            let parameters = function.parameters.map { parameter -> String in
                // Bindings have the names, the order and the default values in their own code.
                let name = "\(parameter.label ?? "_") \(parameter.name)"
                let value = parameter.defaultValue.map { "=\($0)" } ?? ""
                switch parameter.type {
                case .value(let type): return "\(name):\(type.swift)\(value)"
                case .callback(let callback):
                    return "\(name):\(callback.style)\(callback.parameters.map(\.swift))\(callback.result.swift)"
                }
            }
            lines.append(
                "\(function.symbol) \(function.kind) \(function.style) \(parameters) \(function.result.swift) \(function.isDirect)")
        }
        // FNV-1a.
        return lines.joined(separator: "\n").utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
}

/// The largest number of arguments in a slots variant. The addon for Node.js has the same limit.
let maximumSlots = 32

/// Change it when the thunks, the codec or the event format change. See docs/abi.md.
public let abiVersion = 2
