import Foundation

/// Commands of protocol v1 implemented by firmware V0.8. The destructive console command
/// (`RESET YES`) is deliberately not representable.
enum DeviceCommand: Sendable, Hashable {
    case info
    case stats
    case clock
    case config
    /// Events with an ID greater than `after`.
    case events(after: Int64, limit: Int)
    case acknowledge(through: Int64)
    case synchronizeClock(epochSeconds: Int64)
    case setSessionGap(milliseconds: Int64)

    static let recordIDRange: ClosedRange<Int64> = 0...Int64(UInt32.max)
    static let pageLimitRange = 1...5
    /// 2020-01-01 through 2099-12-31, UTC.
    static let epochSecondsRange: ClosedRange<Int64> = 1_577_836_800...4_102_444_799
    static let sessionGapRange: ClosedRange<Int64> = 30_000...3_600_000

    /// The command line including its LF terminator.
    func encoded() throws(ProtocolError) -> Data {
        Data("API \(try body())\n".utf8)
    }

    private func body() throws(ProtocolError) -> String {
        switch self {
        case .info: return "INFO"
        case .stats: return "STATS"
        case .clock: return "CLOCK"
        case .config: return "CONFIG"
        case .events(let after, let limit):
            guard Self.recordIDRange.contains(after), Self.pageLimitRange.contains(limit) else {
                throw .invalidArgument
            }
            return "EVENTS \(after) \(limit)"
        case .acknowledge(let cursor):
            guard Self.recordIDRange.contains(cursor) else { throw .invalidArgument }
            return "ACK \(cursor)"
        case .synchronizeClock(let epochSeconds):
            guard Self.epochSecondsRange.contains(epochSeconds) else { throw .invalidArgument }
            return "SYNC \(epochSeconds)"
        case .setSessionGap(let milliseconds):
            guard Self.sessionGapRange.contains(milliseconds) else { throw .invalidArgument }
            return "SET SESSION_GAP_MS \(milliseconds)"
        }
    }
}
