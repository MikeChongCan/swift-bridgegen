// The compiler plugin behind `@BridgeExport`. The attribute is only a marker, so every expansion is empty.
//
// It does not use swift-syntax: building that adds minutes to the first release build of each app. The compiler
// talks to a plugin over stdin and stdout: an 8 byte little-endian length, then JSON. We tell the compiler that
// we know only protocol version 1. The compiler must support it, because old macro packages use it.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(ucrt)
import ucrt
#endif

@main
struct MarkerPlugin {
    static func main() {
        #if canImport(ucrt)
        _ = _setmode(0, _O_BINARY)
        _ = _setmode(1, _O_BINARY)
        #endif
        while let header = readBytes(8) {
            let length = header.reversed().reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, let message = readBytes(length) else { return }
            send(reply(to: messageName(message)))
        }
    }

    /// A message is a JSON object with one key, the name of the message.
    static func messageName(_ json: [UInt8]) -> String {
        let quote = UInt8(ascii: "\"")
        guard let start = json.firstIndex(of: quote),
            let end = json[(start + 1)...].firstIndex(of: quote)
        else { return "" }
        return String(decoding: json[(start + 1)..<end], as: UTF8.self)
    }

    static func reply(to message: String) -> String {
        switch message {
        case "getCapability":
            return #"{"getCapabilityResult":{"capability":{"protocolVersion":1}}}"#
        case "expandAttachedMacro":
            return #"{"expandAttachedMacroResult":{"expandedSources":[],"diagnostics":[]}}"#
        default:
            write("SwiftBridgeMacros: unknown compiler message '\(message)'\n".utf8, to: 2)
            exit(1)
        }
    }

    // File descriptors, because the C variables `stdin` and `stdout` are not concurrency-safe in Swift 6.

    /// Returns nil at the end of the input.
    static func readBytes(_ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let received = bytes.withUnsafeMutableBytes { read(0, $0.baseAddress! + offset, numericCast(count - offset)) }
            guard received > 0 else { return nil }
            offset += Int(received)
        }
        return bytes
    }

    static func send(_ json: String) {
        let header = (0..<8).map { UInt8(truncatingIfNeeded: json.utf8.count >> ($0 * 8)) }
        write(header + json.utf8, to: 1)
    }

    static func write(_ message: some Sequence<UInt8>, to descriptor: Int32) {
        let bytes = Array(message)
        var offset = 0
        while offset < bytes.count {
            let sent = bytes.withUnsafeBytes { buffer in
                #if canImport(Darwin)
                Darwin.write(descriptor, buffer.baseAddress! + offset, bytes.count - offset)
                #elseif canImport(Glibc)
                Glibc.write(descriptor, buffer.baseAddress! + offset, bytes.count - offset)
                #elseif canImport(Musl)
                Musl.write(descriptor, buffer.baseAddress! + offset, bytes.count - offset)
                #else
                _write(descriptor, buffer.baseAddress! + offset, numericCast(bytes.count - offset))
                #endif
            }
            guard sent > 0 else { exit(1) }
            offset += Int(sent)
        }
    }
}
