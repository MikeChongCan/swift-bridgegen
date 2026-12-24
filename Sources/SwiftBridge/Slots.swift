/// A number in one 64-bit slot. Hosts that cannot call C functions with any signature, such as Node.js, use slots for
/// functions that have only numbers.
public protocol BridgeSlot {
    init(bridgeSlot: UInt64)
    var bridgeSlot: UInt64 { get }
}

extension BridgeSlot where Self: FixedWidthInteger {
    /// Smaller integers are sign-extended or zero-extended.
    public init(bridgeSlot: UInt64) { self.init(truncatingIfNeeded: bridgeSlot) }
    public var bridgeSlot: UInt64 { UInt64(truncatingIfNeeded: self) }
}

extension Int8: BridgeSlot {}
extension Int16: BridgeSlot {}
extension Int32: BridgeSlot {}
extension Int64: BridgeSlot {}
extension UInt8: BridgeSlot {}
extension UInt16: BridgeSlot {}
extension UInt32: BridgeSlot {}

extension Bool: BridgeSlot {
    public init(bridgeSlot: UInt64) { self = bridgeSlot != 0 }
    public var bridgeSlot: UInt64 { self ? 1 : 0 }
}

extension Float: BridgeSlot {
    public init(bridgeSlot: UInt64) { self.init(bitPattern: UInt32(truncatingIfNeeded: bridgeSlot)) }
    public var bridgeSlot: UInt64 { UInt64(bitPattern) }
}

extension Double: BridgeSlot {
    public init(bridgeSlot: UInt64) { self.init(bitPattern: bridgeSlot) }
    public var bridgeSlot: UInt64 { bitPattern }
}

extension UnsafeMutableRawPointer {
    public init(bridgeSlot: UInt64) {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: UInt(bridgeSlot)) else {
            fatalError("SwiftBridge: null object")
        }
        self = pointer
    }
}
