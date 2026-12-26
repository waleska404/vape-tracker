import Foundation

/// In-memory model of an accessory running firmware V0.8: its record ring, clock and
/// answers to API commands. It follows `VapeTracker_V08.ino`, including its quirks.
struct SimulatedAccessory: Sendable {
    private enum Content: Sendable {
        /// Recorded without a synchronized clock.
        case event(uptimeMs: Int64)
        case timedEvent(epochMs: Int64)
        case reset
        case clockAnchor(epochSeconds: Int64, uptimeMs: Int64)
    }

    private struct Record: Sendable {
        let id: Int64
        let bootID: Int64
        let content: Content
        var durationMs: Int64 = 0
        var userMode = UserMode.personal

        var isEvent: Bool {
            switch content {
            case .event, .timedEvent: true
            case .reset, .clockAnchor: false
            }
        }
    }

    private static let uptimeWrap: Int64 = 1 << 32
    private static let longestComparableGap: Int64 = (1 << 31) - 1
    /// Longer events do not fit next to a timestamp and are stored without one.
    private static let longestTimedDuration: Int64 = (1 << 22) - 1

    let board: String
    let slotCount: Int

    // Persistent across reboots.
    private var records: [Record] = []
    private var lastRecordID: Int64 = 0
    private var sessionGapMs = DeviceConfiguration.defaultSessionGapMs
    private var totals: [UserMode: (count: Int64, durationMs: Int64)] = [:]

    // Lost on reboot.
    private var bootID: Int64 = 1
    private var clockAnchor: (epochMs: Int64, uptimeMs: Int64)?
    private var acknowledgedCursor: Int64 = 0

    /// Actual time, which the accessory itself does not know until it is synchronized.
    private var wallClockMs: Int64
    private var poweredOnAtMs: Int64

    /// An activation is in progress, so every API command is answered with BUSY.
    var isDetecting = false
    var currentMode = UserMode.personal

    init(poweredOnAtMs: Int64, slotCount: Int = 99, board: String = "ARDUINO_MEGA_2560") {
        self.slotCount = slotCount
        self.board = board
        self.poweredOnAtMs = poweredOnAtMs
        wallClockMs = poweredOnAtMs
    }

    private var uptimeMs: Int64 { wallClockMs - poweredOnAtMs }

    // MARK: Physical world

    /// Lets time pass. Going backwards is ignored.
    mutating func advance(toMs epochMs: Int64) {
        wallClockMs = max(wallClockMs, epochMs)
    }

    mutating func recordPuff(atMs epochMs: Int64, durationMs: Int64, by userMode: UserMode) {
        advance(toMs: epochMs)
        let content: Content = if let clockMs, durationMs <= Self.longestTimedDuration {
            .timedEvent(epochMs: clockMs)
        } else {
            .event(uptimeMs: uptimeMs % Self.uptimeWrap)
        }
        advance(toMs: wallClockMs + durationMs)
        let total = totals[userMode] ?? (0, 0)
        totals[userMode] = (total.count + 1, total.durationMs + durationMs)
        append(content, durationMs: durationMs, userMode: userMode)
    }

    mutating func reboot(atMs epochMs: Int64) {
        advance(toMs: epochMs)
        poweredOnAtMs = wallClockMs
        // Reuses the ID of a power-on that stored nothing.
        bootID = (records.last?.bootID ?? 0) + 1
        clockAnchor = nil
        acknowledgedCursor = 0
        isDetecting = false
        currentMode = .personal
    }

    /// The console's `RESET YES`, typed by someone at the accessory.
    mutating func resetHistory() {
        totals = [:]
        append(.reset)
    }

    private mutating func append(_ content: Content, durationMs: Int64 = 0, userMode: UserMode = .personal) {
        lastRecordID += 1
        records.append(Record(
            id: lastRecordID, bootID: bootID, content: content, durationMs: durationMs, userMode: userMode
        ))
        if records.count > slotCount { records.removeFirst() }
    }

    // MARK: Commands

    /// The lines printed in answer to one command line, without terminators.
    mutating func respond(to line: String) -> [String] {
        guard line.hasPrefix("API ") else { return ["Unknown command. Type HELP"] }
        guard !isDetecting else { return [Self.error("BUSY")] }
        let command = String(line.dropFirst(4))
        switch command {
        case "INFO": return [info]
        case "STATS": return [stats]
        case "CLOCK":
            return [#"{"type":"clock","synced":\#(clockAnchor != nil),"unix_utc":\#(Self.seconds(clockMs))}"#]
        case "CONFIG": return [configuration]
        default: break
        }
        if let arguments = Self.arguments(of: command, after: "EVENTS ") {
            guard let arguments, arguments.count == 2, DeviceCommand.pageLimitRange.contains(Int(arguments[1])) else {
                return [Self.error("INVALID_ARGUMENT")]
            }
            return events(after: arguments[0], limit: Int(arguments[1]))
        }
        if let arguments = Self.arguments(of: command, after: "ACK ") {
            guard let arguments, arguments.count == 1, arguments[0] <= lastRecordID else {
                return [Self.error("INVALID_CURSOR")]
            }
            acknowledgedCursor = max(acknowledgedCursor, arguments[0])
            return [#"{"type":"ack","received_after":\#(arguments[0]),"acknowledged_after":\#(acknowledgedCursor),"persistent":false}"#]
        }
        if command.hasPrefix("SYNC ") {
            let text = command.dropFirst(5)
            guard text.count == 10, text.allSatisfy(\.isASCIIDigit), let seconds = Int64(text),
                  DeviceCommand.epochSecondsRange.contains(seconds)
            else {
                return [Self.error("INVALID_EPOCH")]
            }
            synchronizeClock(epochSeconds: seconds)
            return [#"{"type":"sync","ok":true,"unix_utc":\#(seconds),"refresh_history":true}"#]
        }
        if let arguments = Self.arguments(of: command, after: "SET SESSION_GAP_MS ") {
            guard let arguments, arguments.count == 1, DeviceCommand.sessionGapRange.contains(arguments[0]) else {
                return [Self.error("INVALID_ARGUMENT")]
            }
            sessionGapMs = arguments[0]
            return [configuration]
        }
        return [Self.error("UNKNOWN_COMMAND")]
    }

    mutating func synchronizeClock(epochSeconds: Int64) {
        append(.clockAnchor(epochSeconds: epochSeconds, uptimeMs: uptimeMs % Self.uptimeWrap))
        clockAnchor = (epochSeconds * 1000, uptimeMs)
    }

    /// What the accessory believes the time is.
    private var clockMs: Int64? {
        clockAnchor.map { $0.epochMs + uptimeMs - $0.uptimeMs }
    }

    // MARK: Answers

    private var visibleEvents: [Record] {
        let start = records.lastIndex { if case .reset = $0.content { true } else { false } }.map { $0 + 1 } ?? 0
        return records[start...].filter(\.isEvent)
    }

    private var bounds: String {
        let events = visibleEvents
        let reset = records.last { if case .reset = $0.content { true } else { false } }
        return #""oldest_id":\#(Self.nullable(events.first?.id)),"newest_id":\#(Self.nullable(events.last?.id)),"reset_id":\#(Self.nullable(reset?.id))"#
    }

    private var info: String {
        #"{"type":"info","protocol":1,"firmware":"0.8","device_id":null,"board":"\#(board)","boot_id":\#(bootID),"clock_synced":\#(clockAnchor != nil),"record_slots":\#(slotCount),"events_retained":\#(visibleEvents.count),\#(bounds),"last_record_id":\#(lastRecordID),"max_page":5}"#
    }

    private var stats: String {
        let personal = totals[.personal] ?? (0, 0)
        let guest = totals[.guest] ?? (0, 0)
        return #"{"type":"stats","personal_puffs":\#(personal.count),"guest_puffs":\#(guest.count),"personal_duration_ms":\#(personal.durationMs),"guest_duration_ms":\#(guest.durationMs),"guest_mode":\#(currentMode == .guest)}"#
    }

    private var configuration: String {
        #"{"type":"config","session_gap_ms":\#(sessionGapMs),"min_session_gap_ms":30000,"max_session_gap_ms":3600000}"#
    }

    private func events(after cursor: Int64, limit: Int) -> [String] {
        guard cursor <= lastRecordID else { return [Self.error("CURSOR_AHEAD")] }
        let retained = visibleEvents
        let pending = retained.filter { $0.id > cursor }
        let page = pending.prefix(limit)
        let isBeforeRetained = cursor > 0 && retained.first.map { cursor < $0.id } ?? false
        return page.map(row) + [
            #"{"type":"events_end","returned":\#(page.count),"next_after":\#(page.last?.id ?? cursor),"has_more":\#(pending.count > page.count),\#(bounds),"cursor_before_retained":\#(isBeforeRetained)}"#,
        ]
    }

    private func row(_ record: Record) -> String {
        let (uptimeMs, time) = resolveTime(of: record)
        return #"{"type":"event","id":\#(record.id),"boot_id":\#(record.bootID),"start_ms":\#(Self.nullable(uptimeMs)),"unix_utc":\#(Self.seconds(time.epochMs)),"time_quality":"\#(time.quality.rawValue)","duration_ms":\#(record.durationMs),"user":"\#(record.userMode.rawValue)"}"#
    }

    /// Derives what was not stored from the clock anchors of the same power-on, as long as
    /// they are still in the ring.
    private func resolveTime(of record: Record) -> (uptimeMs: Int64?, time: EventTime) {
        let anchors = records.compactMap { candidate -> (id: Int64, epochMs: Int64, uptimeMs: Int64)? in
            guard candidate.bootID == record.bootID,
                  case .clockAnchor(let epochSeconds, let uptimeMs) = candidate.content
            else { return nil }
            return (candidate.id, epochSeconds * 1000, uptimeMs)
        }
        switch record.content {
        case .event(let uptimeMs):
            guard let anchor = anchors.first(where: { $0.id > record.id }) else { return (uptimeMs, .unknown) }
            let elapsed = (anchor.uptimeMs - uptimeMs + Self.uptimeWrap) % Self.uptimeWrap
            guard elapsed <= Self.longestComparableGap else { return (uptimeMs, .unknown) }
            return (uptimeMs, .backfilled(epochMs: anchor.epochMs - elapsed))
        case .timedEvent(let epochMs):
            guard let anchor = anchors.last(where: { $0.id < record.id }), epochMs >= anchor.epochMs,
                  epochMs - anchor.epochMs < Self.uptimeWrap
            else { return (nil, .synced(epochMs: epochMs)) }
            return ((anchor.uptimeMs + epochMs - anchor.epochMs) % Self.uptimeWrap, .synced(epochMs: epochMs))
        case .reset, .clockAnchor:
            return (nil, .unknown)
        }
    }

    // MARK: Formatting and parsing

    private static func error(_ code: String) -> String { #"{"type":"error","code":"\#(code)"}"# }

    private static func nullable(_ value: Int64?) -> String { value.map(String.init) ?? "null" }

    private static func seconds(_ epochMs: Int64?) -> String {
        guard let epochMs else { return "null" }
        let fraction = String(epochMs % 1000)
        return "\(epochMs / 1000).\(String(repeating: "0", count: 3 - fraction.count))\(fraction)"
    }

    /// Nil if `command` does not start with `prefix`; `.some(nil)` if its arguments are not
    /// unsigned 32-bit numbers.
    private static func arguments(of command: String, after prefix: String) -> [Int64]?? {
        guard command.hasPrefix(prefix) else { return nil }
        var values: [Int64] = []
        for token in command.dropFirst(prefix.count).split(separator: " ") {
            guard token.allSatisfy(\.isASCIIDigit), let value = UInt32(token) else { return .some(nil) }
            values.append(Int64(value))
        }
        return .some(values)
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
