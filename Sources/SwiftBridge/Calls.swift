// Helpers that the generated thunks call. No error leaves these functions: it becomes a status in the result.

/// Writes an exported error type (index, then value) and returns true, or returns false for any other error.
public typealias BridgeErrorWriter = @Sendable (any Error, inout BridgeWriter) -> Bool

enum ResultStatus: UInt8 {
    case value = 0
    case exportedError = 1
    case otherError = 2
    case cancelled = 3
    case bridgeError = 4
}

private func encodeFailure(_ error: any Error, _ errors: BridgeErrorWriter) -> BridgeWriter {
    var writer = BridgeWriter()
    if error is CancellationError {
        writer.fixed(ResultStatus.cancelled.rawValue)
        return writer
    }
    writer.fixed(ResultStatus.exportedError.rawValue)
    if errors(error, &writer) { return writer }
    writer = BridgeWriter()
    writer.fixed(ResultStatus.otherError.rawValue)
    String(reflecting: type(of: error)).bridgeWrite(&writer)
    String(describing: error).bridgeWrite(&writer)
    return writer
}

private func encodeBridgeError(_ error: any Error) -> BridgeWriter {
    var writer = BridgeWriter()
    writer.fixed(ResultStatus.bridgeError.rawValue)
    String(describing: error).bridgeWrite(&writer)
    return writer
}

private func decodeArguments<Arguments>(
    _ bytes: UnsafePointer<UInt8>?, _ length: Int64, _ decode: (inout BridgeReader) throws -> Arguments
) throws -> Arguments {
    var reader = BridgeReader(bytes, length)
    let arguments = try decode(&reader)
    try reader.finish()
    return arguments
}

/// A synchronous call. The caller frees the block.
public func bridgeCall<Arguments>(
    _ bytes: UnsafePointer<UInt8>?, _ length: Int64, _ errors: BridgeErrorWriter,
    _ decode: (inout BridgeReader) throws -> Arguments,
    _ body: (Arguments, inout BridgeWriter) throws -> Void
) -> UnsafeMutablePointer<UInt8> {
    let arguments: Arguments
    do { arguments = try decodeArguments(bytes, length, decode) } catch {
        return makeBlock(encodeBridgeError(error).bytes)
    }
    do {
        var writer = BridgeWriter()
        writer.fixed(ResultStatus.value.rawValue)
        try body(arguments, &writer)
        return makeBlock(writer.bytes)
    } catch {
        return makeBlock(encodeFailure(error, errors).bytes)
    }
}

/// An asynchronous call. The result comes as an event with `id`.
public func bridgeAsync<Arguments>(
    _ session: UnsafeMutableRawPointer, _ id: Int64, _ bytes: UnsafePointer<UInt8>?, _ length: Int64,
    _ errors: @escaping BridgeErrorWriter,
    _ decode: (inout BridgeReader) throws -> Arguments,
    _ body: @escaping @Sendable (Arguments, inout BridgeWriter) async throws -> Void
) {
    let session = BridgeSession.borrow(session)
    let arguments: Transfer<Arguments>
    do { arguments = Transfer(value: try decodeArguments(bytes, length, decode)) } catch {
        return session.send(.result, id, encodeBridgeError(error))
    }
    session.start(id, gate: nil) {
        do {
            var writer = BridgeWriter()
            writer.fixed(ResultStatus.value.rawValue)
            try await body(arguments.value, &writer)
            return writer
        } catch {
            return encodeFailure(error, errors)
        }
    }
}

/// A stream. Each element is an event with `id`. The last event is a result without a value.
public func bridgeStream<Arguments, Stream: AsyncSequence>(
    _ session: UnsafeMutableRawPointer, _ id: Int64, _ bytes: UnsafePointer<UInt8>?, _ length: Int64,
    _ errors: @escaping BridgeErrorWriter,
    _ decode: (inout BridgeReader) throws -> Arguments,
    _ body: @escaping @Sendable (Arguments) async throws -> Stream
)
where Stream: SendableMetatype, Stream.AsyncIterator: SendableMetatype, Stream.Element: BridgeCodable & SendableMetatype {
    let session = BridgeSession.borrow(session)
    let arguments: Transfer<Arguments>
    do { arguments = Transfer(value: try decodeArguments(bytes, length, decode)) } catch {
        return session.send(.result, id, encodeBridgeError(error))
    }
    let gate = CreditGate()
    session.start(id, gate: gate) {
        do {
            var iterator = try await body(arguments.value).makeAsyncIterator()
            while true {
                try await gate.take()
                guard let element = try await iterator.next() else { break }
                var writer = BridgeWriter()
                element.bridgeWrite(&writer)
                session.send(.streamItem, id, writer)
            }
            var writer = BridgeWriter()
            writer.fixed(ResultStatus.value.rawValue)
            return writer
        } catch {
            return encodeFailure(error, errors)
        }
    }
}
