/// The names of one scope in the output, for example the members of one class.
///
/// Hosts change some Swift names (a keyword gets an underscore), so two different Swift names can become the same. Each
/// emitter adds every name that a user can choose in its **final** form. Names that the generator makes contain a `$`.
/// Swift names cannot, so they never collide.
struct Namespace {
    let host: String
    /// Names that a declaration in this scope must not have, because it would hide something.
    var forbidden: Set<String> = []
    private var used: [String: SourceLocation] = [:]

    init(host: String, forbidden: Set<String> = []) {
        self.host = host
        self.forbidden = forbidden
    }

    mutating func add(_ name: String, _ location: SourceLocation) throws {
        func fail(_ text: String) -> Diagnostic {
            Diagnostic(severity: .error, message: "the \(host) name '\(name)' \(text)", location: location)
        }
        guard isIdentifier(name) else { throw fail("is not valid; use another name") }
        if forbidden.contains(name) { throw fail("has another meaning there; use another name") }
        if let other = used.updateValue(location, forKey: name) {
            throw fail("would exist twice (see \(other.file):\(other.line)); rename one")
        }
    }
}

/// Only ASCII: not every host and linker accepts other letters.
func isIdentifier(_ text: String) -> Bool {
    guard let first = text.utf8.first, !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) else { return false }
    return text.utf8.allSatisfy {
        switch $0 {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"):
            return true
        default: return false
        }
    }
}

/// The start of all names in the generated Swift code. User code cannot export names that start with it.
let reservedPrefix = "sbg_"

/// The functions of the runtime in the ABI. Their symbols are `sbg_<Module>__<name>`.
let runtimeFunctions = [
    "interface_hash", "open", "close", "drain", "cancel", "credit", "reply", "alloc", "free", "retain", "release",
    "debug_count",
]

/// Generated Swift code needs backticks around these. Some are keywords only in one place, for example before a type.
let swiftKeywords: Set<String> = [
    "Protocol", "Type", "any", "async", "await", "borrowing", "consuming", "each", "isolated", "nonisolated", "sending", "some",
    "Any", "Self", "as", "associatedtype", "break", "case", "catch", "class", "continue", "default", "defer", "deinit", "do",
    "else", "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if", "import", "in", "init",
    "inout", "internal", "is", "let", "nil", "operator", "precedencegroup", "private", "protocol", "public", "repeat",
    "rethrows", "return", "self", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true", "try",
    "typealias", "var", "where", "while",
]
