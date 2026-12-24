import SwiftBridge

// Functions with plain values.

/// Adds two numbers.
@BridgeExport
func add(_ a: Int, _ b: Int) -> Int { a &+ b }

@BridgeExport
func isEven(_ value: Int32) -> Bool { value % 2 == 0 }

@BridgeExport
func half(of value: Double) -> Double { value / 2 }

/// Says hello.
@BridgeExport
func greet(_ name: String, times: Int = 1, punctuation: String = "!") -> String {
    Array(repeating: "Hello, \(name)", count: times).joined(separator: " ") + punctuation
}

@BridgeExport
func reversed(_ bytes: [UInt8]) -> [UInt8] { bytes.reversed() }

@BridgeExport("sumOfDoubles")
func sum(_ values: [Double]) -> Double { values.reduce(0, +) }

@BridgeExport
func sum(_ values: [Int]) -> Int { values.reduce(0, +) }

@BridgeExport
func wordCounts(_ text: String) -> [String: Int] {
    text.split(separator: " ").reduce(into: [:]) { $0[String($1), default: 0] += 1 }
}

@BridgeExport
func unique(_ values: [Int]) -> Set<Int> { Set(values) }

@BridgeExport
func firstWord(_ text: String?) -> String? { text?.split(separator: " ").first.map(String.init) }

/// A name that is a keyword in Swift and in the hosts.
@BridgeExport
func `default`(in: Int, class: Int) -> Int { `in` - `class` }

/// Every number type.
@BridgeExport
struct Numbers: Equatable {
    var bool: Bool
    var int: Int
    var int8: Int8
    var int16: Int16
    var int32: Int32
    var int64: Int64
    var uint: UInt
    var uint8: UInt8
    var uint16: UInt16
    var uint32: UInt32
    var uint64: UInt64
    var float: Float
    var double: Double
}

@BridgeExport
func echoNumbers(_ value: Numbers) -> Numbers { value }

@BridgeExport
func directInt8(_ value: Int8) -> Int8 { value }

@BridgeExport
func directUInt32(_ value: UInt32) -> UInt32 { value }

@BridgeExport
func directFloat(_ value: Float) -> Float { value }

@BridgeExport
func echoUInt(_ value: UInt) -> UInt { value }

@BridgeExport
func maxUInt() -> UInt { .max }

@BridgeExport
func echoInt(_ value: Int) -> Int { value }

@BridgeExport
func echoInt64(_ value: Int64) -> Int64 { value }

// Structs and enums.

@BridgeExport
struct Point: Hashable {
    var x, y: Double
}

/// A struct with all kinds of fields.
@BridgeExport
struct Profile {
    /// The display name.
    var name: String
    var nickname: String?
    var home: Point
    var tags: [String]
    var scores: [String: Double]
    var favorite: Color
    var shapes: [Shape]
    var avatar: [UInt8]
    var lucky: Set<Int>
    var matrix: [[Int]]
    var maybePoints: [Point?]

    // Not a stored property, so hosts do not see it.
    var initials: String { String(name.prefix(1)) }
}

@BridgeExport
enum Color: String {
    case red, green
    case blue = "azure"
}

@BridgeExport
enum Priority: Int {
    case low = 1
    case medium
    case high = 10
}

/// An enum with values.
@BridgeExport
indirect enum Shape {
    /// A circle.
    case circle(center: Point, radius: Double)
    case label(String)
    case line(Point, Point)
    case group([Shape])
    case scaled(Shape, by: Double)
    case empty
}

@BridgeExport
func echoProfile(_ profile: Profile) -> Profile { profile }

@BridgeExport
func echoShape(_ shape: Shape) -> Shape { shape }

@BridgeExport
func area(_ shape: Shape) -> Double {
    switch shape {
    case .circle(_, let radius): return 3 * radius * radius
    case .group(let shapes): return shapes.map(area).reduce(0, +)
    case .scaled(let shape, let factor): return area(shape) * factor * factor
    case .label, .line, .empty: return 0
    }
}

@BridgeExport
func nextColor(after color: Color = .red) -> Color {
    switch color {
    case .red: return .green
    case .green: return .blue
    case .blue: return .red
    }
}

@BridgeExport
func priorityName(_ priority: Priority?) -> String { priority.map { "\($0)" } ?? "none" }

typealias Matrix = [[Double]]

@BridgeExport
func transpose(_ matrix: Matrix) -> Matrix {
    guard let first = matrix.first else { return [] }
    return first.indices.map { column in matrix.map { $0[column] } }
}
