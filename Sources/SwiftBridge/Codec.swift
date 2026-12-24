// The binary codec. The format is in docs/abi.md. Keep both in step.

public enum BridgeCodecError: Error, CustomStringConvertible {
    case truncated(needed: Int, available: Int)
    case trailingBytes(Int)
    case invalidTag(type: String, tag: Int)
    case invalidUTF8
    case integerOutOfRange(type: String)

    public var description: String {
        switch self {
        case .truncated(let needed, let available):
            return "truncated data: need \(needed) bytes, have \(available)"
        case .trailingBytes(let count): return "\(count) bytes left after the last value"
        case .invalidTag(let type, let tag): return "invalid tag \(tag) for \(type)"
        case .invalidUTF8: return "a string is not valid UTF-8"
        case .integerOutOfRange(let type): return "an integer does not fit in \(type) on this platform"
        }
    }
}

/// Reads values from bytes that the host owns. Everything it returns is a copy.
public struct BridgeReader {
    private let buffer: UnsafeRawBufferPointer
    private var offset = 0

    public init(_ buffer: UnsafeRawBufferPointer) { self.buffer = buffer }

    init(_ pointer: UnsafePointer<UInt8>?, _ length: Int64) {
        buffer = UnsafeRawBufferPointer(start: pointer, count: pointer == nil ? 0 : Int(length))
    }

    public var remaining: Int { buffer.count - offset }

    mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer {
        guard count >= 0, count <= remaining else {
            throw BridgeCodecError.truncated(needed: count, available: remaining)
        }
        defer { offset += count }
        return UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + count)])
    }

    public mutating func fixed<T: FixedWidthInteger & BitwiseCopyable>(_: T.Type) throws -> T {
        T(littleEndian: try take(MemoryLayout<T>.size).loadUnaligned(as: T.self))
    }

    public mutating func tag() throws -> Int { Int(try fixed(UInt32.self)) }

    /// The number of elements of a collection. Every element has at least one byte, so a wrong count is an error at
    /// once and does not cost time or memory.
    mutating func count() throws -> Int {
        let count = Int(try fixed(UInt32.self))
        guard count <= remaining else { throw BridgeCodecError.truncated(needed: count, available: remaining) }
        return count
    }

    public func finish() throws {
        if remaining != 0 { throw BridgeCodecError.trailingBytes(remaining) }
    }
}

/// Collects encoded bytes. It also keeps the object references inside those bytes, so that they can be
/// released if the bytes never reach the host.
public struct BridgeWriter {
    var bytes: [UInt8] = []
    var retained: [UnsafeMutableRawPointer] = []

    public init() {}

    public var encodedBytes: [UInt8] { bytes }

    public mutating func fixed<T: FixedWidthInteger & BitwiseCopyable>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    public mutating func tag(_ value: Int) { fixed(UInt32(value)) }

    mutating func count(_ value: Int) {
        guard let count = UInt32(exactly: value) else { fatalError("SwiftBridge: more than 2^32 elements in one value") }
        fixed(count)
    }

    func discard() { for object in retained { bridgeReleaseObject(object) } }
}

/// A value that can cross the bridge. The generator adds this conformance to exported types.
public protocol BridgeCodable {
    static func bridgeRead(_ reader: inout BridgeReader) throws -> Self
    func bridgeWrite(_ writer: inout BridgeWriter)
    /// True if an array of this type has the same bytes in memory as in the codec.
    static var bridgeIsBitwise: Bool { get }
}

extension BridgeCodable {
    public static var bridgeIsBitwise: Bool { false }
}

extension BridgeCodable where Self: FixedWidthInteger & BitwiseCopyable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Self { try reader.fixed(Self.self) }
    public func bridgeWrite(_ writer: inout BridgeWriter) { writer.fixed(self) }
    public static var bridgeIsBitwise: Bool { Self(1).littleEndian == 1 }
}

extension Int8: BridgeCodable {}
extension Int16: BridgeCodable {}
extension Int32: BridgeCodable {}
extension Int64: BridgeCodable {}
extension UInt8: BridgeCodable {}
extension UInt16: BridgeCodable {}
extension UInt32: BridgeCodable {}
extension UInt64: BridgeCodable {}

// Int and UInt are always 64 bits in the codec, also on 32-bit targets.
extension Int: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Int {
        guard let value = Int(exactly: try reader.fixed(Int64.self)) else {
            throw BridgeCodecError.integerOutOfRange(type: "Int")
        }
        return value
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) { writer.fixed(Int64(self)) }
    public static var bridgeIsBitwise: Bool { MemoryLayout<Int>.size == 8 && 1.littleEndian == 1 }
}

extension UInt: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> UInt {
        guard let value = UInt(exactly: try reader.fixed(UInt64.self)) else {
            throw BridgeCodecError.integerOutOfRange(type: "UInt")
        }
        return value
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) { writer.fixed(UInt64(self)) }
    public static var bridgeIsBitwise: Bool { MemoryLayout<UInt>.size == 8 && 1.littleEndian == 1 }
}

extension Double: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Double {
        Double(bitPattern: try reader.fixed(UInt64.self))
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) { writer.fixed(bitPattern) }
    public static var bridgeIsBitwise: Bool { 1.littleEndian == 1 }
}

extension Float: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Float {
        Float(bitPattern: try reader.fixed(UInt32.self))
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) { writer.fixed(bitPattern) }
    public static var bridgeIsBitwise: Bool { 1.littleEndian == 1 }
}

extension Bool: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Bool {
        switch try reader.fixed(UInt8.self) {
        case 0: return false
        case 1: return true
        case let tag: throw BridgeCodecError.invalidTag(type: "Bool", tag: Int(tag))
        }
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) { writer.fixed(UInt8(self ? 1 : 0)) }
}

extension String: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> String {
        let bytes = try reader.take(try reader.count())
        // `String(validating:as:)` needs macOS 15. Decoding repairs invalid input, so a difference means it was invalid.
        let value = String(decoding: bytes, as: UTF8.self)
        guard value.utf8.elementsEqual(bytes) else { throw BridgeCodecError.invalidUTF8 }
        return value
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) {
        writer.count(utf8.count)
        writer.bytes.append(contentsOf: utf8)
    }
}

extension Optional: BridgeCodable where Wrapped: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Wrapped? {
        try Bool.bridgeRead(&reader) ? try Wrapped.bridgeRead(&reader) : nil
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) {
        (self != nil).bridgeWrite(&writer)
        self?.bridgeWrite(&writer)
    }
}

extension Array: BridgeCodable where Element: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> [Element] {
        let count = try reader.count()
        if Element.bridgeIsBitwise {
            let (size, overflow) = count.multipliedReportingOverflow(by: MemoryLayout<Element>.stride)
            let bytes = try reader.take(overflow ? .max : size)
            return [Element](unsafeUninitializedCapacity: count) { target, initialized in
                UnsafeMutableRawBufferPointer(target).copyMemory(from: bytes)
                initialized = count
            }
        }
        var result: [Element] = []
        result.reserveCapacity(count)
        for _ in 0..<count { result.append(try Element.bridgeRead(&reader)) }
        return result
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) {
        writer.count(count)
        if Element.bridgeIsBitwise {
            withUnsafeBytes { writer.bytes.append(contentsOf: $0) }
        } else {
            for element in self { element.bridgeWrite(&writer) }
        }
    }
}

extension Set: BridgeCodable where Element: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Set<Element> {
        Set(try [Element].bridgeRead(&reader))
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) { Array(self).bridgeWrite(&writer) }
}

extension Dictionary: BridgeCodable where Key: BridgeCodable, Value: BridgeCodable {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> [Key: Value] {
        let count = try reader.count()
        var result: [Key: Value] = [:]
        for _ in 0..<count {
            let key = try Key.bridgeRead(&reader)
            result[key] = try Value.bridgeRead(&reader)
        }
        return result
    }
    public func bridgeWrite(_ writer: inout BridgeWriter) {
        writer.count(count)
        for (key, value) in self {
            key.bridgeWrite(&writer)
            value.bridgeWrite(&writer)
        }
    }
}
