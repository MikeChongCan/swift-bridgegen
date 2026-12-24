#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import ucrt
#endif

let liveObjects = Counter()
let liveBlocks = Counter()

/// A class or actor that hosts hold by reference. A handle is one strong reference.
///
/// In the codec it is the address (8 bytes) and it always moves one strong reference to the receiver.
public protocol BridgeObject: AnyObject, BridgeCodable {}

extension BridgeObject {
    public static func bridgeRead(_ reader: inout BridgeReader) throws -> Self {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: UInt(try reader.fixed(UInt64.self))) else {
            throw BridgeCodecError.invalidTag(type: "\(Self.self)", tag: 0)
        }
        liveObjects.add(-1)
        return unsafeDowncast(Unmanaged<AnyObject>.fromOpaque(pointer).takeRetainedValue(), to: Self.self)
    }

    public func bridgeWrite(_ writer: inout BridgeWriter) {
        let pointer = bridgeRetainedPointer()
        writer.retained.append(pointer)
        writer.fixed(UInt64(UInt(bitPattern: pointer)))
    }

    func bridgeRetainedPointer() -> UnsafeMutableRawPointer {
        liveObjects.add(1)
        return Unmanaged<AnyObject>.passRetained(self).toOpaque()
    }

    /// Borrows the object behind a handle. The host keeps the handle alive during the call.
    public static func bridgeBorrow(_ pointer: UnsafeMutableRawPointer) -> Self {
        unsafeDowncast(Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue(), to: Self.self)
    }
}

public func bridgeRetainObject(_ pointer: UnsafeMutableRawPointer) {
    liveObjects.add(1)
    _ = Unmanaged<AnyObject>.fromOpaque(pointer).retain()
}

public func bridgeReleaseObject(_ pointer: UnsafeMutableRawPointer) {
    liveObjects.add(-1)
    Unmanaged<AnyObject>.fromOpaque(pointer).release()
}

/// For leak tests: 0 = object references that hosts hold, 1 = blocks not freed, 2 = open sessions, 3 = running calls,
/// 4 = requests that wait for the host.
public func bridgeDebugCount(_ kind: Int32) -> Int64 {
    switch kind {
    case 0: return liveObjects.value
    case 1: return liveBlocks.value
    case 2: return liveSessions.value
    case 3: return runningCalls.value
    case 4: return pendingRequests.value
    default: return -1
    }
}

// MARK: Blocks

// A block is one malloc allocation: a UInt64 length (little endian), then that many bytes.
let blockHeader = 8

public func bridgeAllocateBlock(_ length: Int64) -> UnsafeMutablePointer<UInt8> {
    guard length >= 0, let raw = malloc(blockHeader + Int(length)) else {
        fatalError("SwiftBridge: cannot allocate \(length) bytes")
    }
    liveBlocks.add(1)
    raw.storeBytes(of: UInt64(length).littleEndian, as: UInt64.self)
    return raw.assumingMemoryBound(to: UInt8.self)
}

public func bridgeFreeBlock(_ block: UnsafeMutablePointer<UInt8>?) {
    guard let block else { return }
    liveBlocks.add(-1)
    free(block)
}

func makeBlock(_ bytes: [UInt8]) -> UnsafeMutablePointer<UInt8> {
    let block = bridgeAllocateBlock(Int64(bytes.count))
    bytes.withUnsafeBytes { source in
        UnsafeMutableRawBufferPointer(start: block + blockHeader, count: bytes.count).copyMemory(from: source)
    }
    return block
}

func readBlock(_ block: UnsafeMutablePointer<UInt8>) -> UnsafeRawBufferPointer {
    let length = UInt64(littleEndian: UnsafeRawPointer(block).load(as: UInt64.self))
    return UnsafeRawBufferPointer(start: block + blockHeader, count: Int(length))
}
