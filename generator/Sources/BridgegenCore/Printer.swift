/// Collects lines with indentation.
struct Printer {
    private(set) var text = ""
    private var depth = 0
    private let unit: String

    init(indent: String) { unit = indent }

    mutating func line(_ content: String = "") {
        if content.isEmpty {
            text += "\n"
            return
        }
        for part in content.split(separator: "\n", omittingEmptySubsequences: false) {
            text += part.isEmpty ? "\n" : String(repeating: unit, count: depth) + part + "\n"
        }
    }

    mutating func indented(_ body: (inout Printer) -> Void) {
        depth += 1
        body(&self)
        depth -= 1
    }

    mutating func block(_ open: String, _ close: String = "}", _ body: (inout Printer) -> Void) {
        line(open)
        indented(body)
        line(close)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
