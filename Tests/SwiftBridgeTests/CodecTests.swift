import Testing

@testable import SwiftBridge

private func encode(_ value: some BridgeCodable) -> [UInt8] {
    var writer = BridgeWriter()
    value.bridgeWrite(&writer)
    return writer.encodedBytes
}

private func decode<T: BridgeCodable>(_ bytes: [UInt8], as type: T.Type = T.self) throws -> T {
    try bytes.withUnsafeBytes { buffer in
        var reader = BridgeReader(buffer)
        let value = try T.bridgeRead(&reader)
        try reader.finish()
        return value
    }
}

private func expectRoundTrip<T: BridgeCodable & Equatable>(_ values: T..., sourceLocation: SourceLocation = #_sourceLocation) throws {
    for value in values { #expect(try decode(encode(value)) == value, sourceLocation: sourceLocation) }
}

@Test func roundTrips() throws {
    try expectRoundTrip(Int.min, 0, .max)
    try expectRoundTrip(UInt.min, .max)
    try expectRoundTrip(Int8.min, .max)
    try expectRoundTrip(Int16.min, .max)
    try expectRoundTrip(Int32.min, .max)
    try expectRoundTrip(Int64.min, .max)
    try expectRoundTrip(UInt8.min, .max)
    try expectRoundTrip(UInt16.min, .max)
    try expectRoundTrip(UInt32.min, .max)
    try expectRoundTrip(UInt64.min, .max)
    try expectRoundTrip(-0.0, .infinity, .leastNonzeroMagnitude)
    try expectRoundTrip(Float.greatestFiniteMagnitude, 1.5)
    try expectRoundTrip(true, false)
    try expectRoundTrip("", "a\0b", "👩‍👩‍👧‍👦 é")
    try expectRoundTrip(Int?.none, 5)
    try expectRoundTrip([[Int]](), [[1, 2], [], [3]])
    try expectRoundTrip([UInt8](repeating: 7, count: 100_000))
    try expectRoundTrip([true, false])
    try expectRoundTrip(["a": [1.5], "b": []])
    try expectRoundTrip(Set([1, 2, 3]))
    #expect(try decode(encode(Double.nan), as: Double.self).isNaN)
}

/// The examples in docs/abi.md. A host in another language can use them as test vectors.
@Test func documentedBytes() {
    #expect(encode(1) == [1, 0, 0, 0, 0, 0, 0, 0])
    #expect(encode(UInt16(0x1234)) == [0x34, 0x12])
    #expect(encode(1.0) == [0, 0, 0, 0, 0, 0, 0xf0, 0x3f])
    #expect(encode("hé") == [3, 0, 0, 0, 0x68, 0xc3, 0xa9])
    #expect(encode(UInt8?.none) == [0])
    #expect(encode(UInt8?.some(9)) == [1, 9])
    #expect(encode([Int16(1), 2]) == [2, 0, 0, 0, 1, 0, 2, 0])
    #expect(encode(["a": true]) == [1, 0, 0, 0, 1, 0, 0, 0, 0x61, 1])
}

@Test func damagedBytesGiveErrors() {
    // A wrong count is an error at once, before any element.
    #expect(throws: BridgeCodecError.self) { try decode([255, 255, 255, 255, 1], as: [Bool].self) }
    #expect(throws: BridgeCodecError.self) { try decode([1, 2], as: Int.self) }
    #expect(throws: BridgeCodecError.self) { try decode([2], as: Bool.self) }
    #expect(throws: BridgeCodecError.self) { try decode([1, 0, 0, 0, 0xff], as: String.self) }
    #expect(throws: BridgeCodecError.self) { try decode([0xff, 0xff, 0xff, 0xff], as: [Int].self) }
    #expect(throws: BridgeCodecError.self) { try decode([0xff, 0xff, 0xff, 0xff], as: [String].self) }
    #expect(throws: BridgeCodecError.self) { try decode([1, 1], as: Bool.self) }
}

@Test func slotsKeepNumbers() {
    #expect(Int8(bridgeSlot: Int8(-5).bridgeSlot) == -5)
    #expect(Int8(-1).bridgeSlot == .max)
    #expect(UInt32.max.bridgeSlot == 0xffff_ffff)
    #expect(Double(bridgeSlot: (-1.5).bridgeSlot) == -1.5)
    #expect(Float(bridgeSlot: Float(0.1).bridgeSlot) == 0.1)
    #expect(Bool(bridgeSlot: true.bridgeSlot))
}

private final class Probe: BridgeObject, Sendable {
    let onDeinit: @Sendable () -> Void
    init(_ onDeinit: @escaping @Sendable () -> Void) { self.onDeinit = onDeinit }
    deinit { onDeinit() }
}

@Test func objectsMoveOneReference() async throws {
    try await confirmation { released in
        try {
            let bytes = encode(Probe { released() })
            let probe = try decode(bytes, as: Probe.self)
            withExtendedLifetime(probe) {}
        }()
    }
}

/// Events that the host never reads must not leak the objects inside.
@Test func closeReleasesObjectsInTheQueue() async {
    await confirmation { released in
        let session = BridgeSession.open(nil, 0, nil)
        var writer = BridgeWriter()
        Probe { released() }.bridgeWrite(&writer)
        BridgeSession.borrow(session).send(.streamItem, 1, writer)
        BridgeSession.close(session)
    }
}

@Test func creditGateWaitsForCredit() async throws {
    let gate = CreditGate()
    gate.add(2)
    try await gate.take()
    try await gate.take()
    let third = Task { try await gate.take() }
    gate.add(1)
    try await third.value
    let cancelled = Task { try await gate.take() }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
}

/// Hosts can write to the message while they send it, and sessions signal at the same time.
@Test func everySessionHasItsOwnMessage() {
    struct Messages: @unchecked Sendable {
        let pointers = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 2)
    }
    let messages = Messages()
    messages.pointers.initialize(repeating: nil, count: 2)
    defer { messages.pointers.deallocate() }
    let sessions = (0..<2).map { index in
        BridgeSession.open(
            { context, zeros in
                UnsafeMutablePointer<UnsafeMutableRawPointer?>(bitPattern: Int(context))?.pointee = zeros
                return 1
            }, Int64(Int(bitPattern: messages.pointers + index)), nil)
    }
    for session in sessions { BridgeSession.borrow(session).send(.result, 1) }
    #expect(messages.pointers[0] != nil && messages.pointers[1] != nil)
    #expect(messages.pointers[0] != messages.pointers[1])
    for session in sessions { BridgeSession.close(session) }
}
