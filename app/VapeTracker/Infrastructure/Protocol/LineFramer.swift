import Foundation

/// Rebuilds NDJSON lines from arbitrarily split bytes. Human-readable firmware logs
/// share the stream and are dropped.
struct LineFramer: Sendable {
    enum Output: Sendable, Hashable {
        /// A complete line whose first non-blank character is `{`. Not yet parsed.
        case json(Data)
        case failure(ProtocolError)
    }

    static let maximumLineLength = 4096

    private var buffer: [UInt8] = []
    private var isDiscardingLine = false

    mutating func append(_ data: Data) -> [Output] {
        var outputs: [Output] = []
        for byte in data {
            if byte == UInt8(ascii: "\n") {
                if !isDiscardingLine, let output = Self.classify(buffer) {
                    outputs.append(output)
                }
                buffer.removeAll(keepingCapacity: true)
                isDiscardingLine = false
            } else if !isDiscardingLine {
                if buffer.count == Self.maximumLineLength {
                    buffer.removeAll(keepingCapacity: true)
                    isDiscardingLine = true
                    outputs.append(.failure(.lineTooLong))
                } else {
                    buffer.append(byte)
                }
            }
        }
        return outputs
    }

    private static func classify(_ line: [UInt8]) -> Output? {
        let blanks: Set<UInt8> = [UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r")]
        guard let first = line.first(where: { !blanks.contains($0) }), first == UInt8(ascii: "{") else {
            return nil
        }
        // Checked on the whole line because a character may be split across chunks.
        guard String(bytes: line, encoding: .utf8) != nil else { return .failure(.invalidEncoding) }
        return .json(Data(line))
    }
}
