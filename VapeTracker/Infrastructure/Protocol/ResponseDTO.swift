import Foundation

// Wire format of protocol v1, field by field. Nullable fields are decoded with
// `decode(T?.self)` so that a missing key is an error while an explicit null is not.

private enum Key: String, CodingKey {
    case type, code, `protocol`, firmware, board, id, user, returned, ok, persistent, synced
    case deviceID = "device_id"
    case bootID = "boot_id"
    case clockSynced = "clock_synced"
    case recordSlots = "record_slots"
    case eventsRetained = "events_retained"
    case oldestID = "oldest_id"
    case newestID = "newest_id"
    case resetID = "reset_id"
    case lastRecordID = "last_record_id"
    case maxPage = "max_page"
    case personalPuffs = "personal_puffs"
    case guestPuffs = "guest_puffs"
    case personalDurationMs = "personal_duration_ms"
    case guestDurationMs = "guest_duration_ms"
    case guestMode = "guest_mode"
    case unixUTC = "unix_utc"
    case sessionGapMs = "session_gap_ms"
    case minSessionGapMs = "min_session_gap_ms"
    case maxSessionGapMs = "max_session_gap_ms"
    case startMs = "start_ms"
    case timeQuality = "time_quality"
    case durationMs = "duration_ms"
    case nextAfter = "next_after"
    case hasMore = "has_more"
    case cursorBeforeRetained = "cursor_before_retained"
    case receivedAfter = "received_after"
    case acknowledgedAfter = "acknowledged_after"
    case refreshHistory = "refresh_history"
}

private typealias Fields = KeyedDecodingContainer<Key>

extension DeviceMessage {
    static let supportedProtocolVersion = 1

    /// Parses and validates one JSON line.
    init(jsonLine: Data) throws(ProtocolError) {
        do {
            self = try JSONDecoder().decode(ResponseDTO.self, from: jsonLine).message
        } catch let error as ProtocolError {
            throw error
        } catch {
            throw .malformedMessage
        }
    }
}

/// Discriminates on `type` and maps to the domain in one pass.
private struct ResponseDTO: Decodable {
    let message: DeviceMessage

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        let type = try fields.decode(String.self, forKey: .type)
        message = switch type {
        case "info": .info(try fields.deviceInfo())
        case "stats": .stats(try fields.deviceStats())
        case "clock": .clock(try fields.deviceClock())
        case "config": .config(try fields.deviceConfiguration())
        case "event": .event(try fields.puffRecord())
        case "events_end": .eventsEnd(try fields.eventsEnd())
        case "ack": .acknowledgement(try fields.acknowledgement())
        case "sync": .clockSynchronized(epochSeconds: try fields.synchronizedEpoch())
        case "error": .error(DeviceErrorCode(rawCode: try fields.decode(String.self, forKey: .code)))
        default: .unknown(type: type)
        }
    }
}

private extension Fields {
    func uint32(_ key: Key) throws -> Int64 {
        Int64(try decode(UInt32.self, forKey: key))
    }

    func nullableUInt32(_ key: Key) throws -> Int64? {
        try decode(UInt32?.self, forKey: key).map(Int64.init)
    }

    func bool(_ key: Key) throws -> Bool {
        try decode(Bool.self, forKey: key)
    }

    /// Unix seconds with a millisecond fraction, as whole milliseconds. Rounds, because
    /// the decimal fraction has no exact binary representation.
    func nullableEpochMs(_ key: Key) throws -> Int64? {
        guard let seconds = try decode(Double?.self, forKey: key) else { return nil }
        guard seconds > 0, seconds < Double(UInt32.max) + 1 else {
            throw ProtocolError.inconsistentData("\(key.rawValue) out of range")
        }
        return Int64((seconds * 1000).rounded())
    }

    func bounds() throws -> HistoryBounds {
        let bounds = HistoryBounds(
            oldestEventID: try nullableUInt32(.oldestID),
            newestEventID: try nullableUInt32(.newestID),
            resetID: try nullableUInt32(.resetID)
        )
        switch (bounds.oldestEventID, bounds.newestEventID) {
        case (nil, nil): return bounds
        case (let oldest?, let newest?) where oldest <= newest: return bounds
        default: throw ProtocolError.inconsistentData("oldest_id and newest_id disagree")
        }
    }

    func deviceInfo() throws -> DeviceInfo {
        // First, so another version is reported as such and not as a malformed message.
        let version = try decode(Int.self, forKey: .protocol)
        guard version == DeviceMessage.supportedProtocolVersion else {
            throw ProtocolError.unsupportedProtocolVersion(version)
        }
        let info = DeviceInfo(
            protocolVersion: version,
            firmwareVersion: try decode(String.self, forKey: .firmware),
            hardwareID: try decode(String?.self, forKey: .deviceID),
            board: try decode(String.self, forKey: .board),
            bootID: try uint32(.bootID),
            isClockSynced: try bool(.clockSynced),
            recordSlots: Int(try uint32(.recordSlots)),
            retainedEventCount: Int(try uint32(.eventsRetained)),
            bounds: try bounds(),
            lastRecordID: try uint32(.lastRecordID),
            maxPageSize: Int(try uint32(.maxPage))
        )
        guard (info.retainedEventCount == 0) == (info.bounds.oldestEventID == nil) else {
            throw ProtocolError.inconsistentData("events_retained disagrees with the bounds")
        }
        guard info.bounds.newestEventID ?? 0 <= info.lastRecordID else {
            throw ProtocolError.inconsistentData("newest_id is after last_record_id")
        }
        guard info.maxPageSize > 0 else {
            throw ProtocolError.inconsistentData("max_page is zero")
        }
        return info
    }

    func deviceStats() throws -> DeviceStats {
        DeviceStats(
            personalCount: try uint32(.personalPuffs),
            guestCount: try uint32(.guestPuffs),
            personalDurationMs: try uint32(.personalDurationMs),
            guestDurationMs: try uint32(.guestDurationMs),
            currentMode: try bool(.guestMode) ? .guest : .personal
        )
    }

    func deviceClock() throws -> DeviceClock {
        switch (try bool(.synced), try nullableEpochMs(.unixUTC)) {
        case (false, nil): return .unsynced
        case (true, let epochMs?): return .synced(epochMs: epochMs)
        default: throw ProtocolError.inconsistentData("synced disagrees with unix_utc")
        }
    }

    func deviceConfiguration() throws -> DeviceConfiguration {
        let gap = try uint32(.sessionGapMs)
        let minimum = try uint32(.minSessionGapMs)
        let maximum = try uint32(.maxSessionGapMs)
        guard minimum <= maximum, (minimum...maximum).contains(gap) else {
            throw ProtocolError.inconsistentData("session_gap_ms outside its limits")
        }
        return DeviceConfiguration(sessionGapMs: gap, allowedSessionGapMs: minimum...maximum)
    }

    func puffRecord() throws -> PuffRecord {
        let id = try uint32(.id)
        guard id > 0 else { throw ProtocolError.inconsistentData("event id is zero") }
        guard let userMode = UserMode(rawValue: try decode(String.self, forKey: .user)) else {
            throw ProtocolError.inconsistentData("unknown user")
        }
        guard let quality = TimeQuality(rawValue: try decode(String.self, forKey: .timeQuality)) else {
            throw ProtocolError.inconsistentData("unknown time_quality")
        }
        let time: EventTime = switch (quality, try nullableEpochMs(.unixUTC)) {
        case (.unknown, nil): .unknown
        case (.backfilled, let epochMs?): .backfilled(epochMs: epochMs)
        case (.synced, let epochMs?): .synced(epochMs: epochMs)
        default: throw ProtocolError.inconsistentData("time_quality disagrees with unix_utc")
        }
        return PuffRecord(
            eventID: id,
            bootID: try uint32(.bootID),
            startUptimeMs: try nullableUInt32(.startMs),
            durationMs: try uint32(.durationMs),
            userMode: userMode,
            time: time
        )
    }

    func eventsEnd() throws -> EventsEnd {
        EventsEnd(
            returned: Int(try uint32(.returned)),
            nextCursor: try uint32(.nextAfter),
            hasMore: try bool(.hasMore),
            bounds: try bounds(),
            isCursorBeforeRetained: try bool(.cursorBeforeRetained)
        )
    }

    func acknowledgement() throws -> CursorAcknowledgement {
        CursorAcknowledgement(
            receivedCursor: try uint32(.receivedAfter),
            highestCursor: try uint32(.acknowledgedAfter),
            isPersistent: try bool(.persistent)
        )
    }

    func synchronizedEpoch() throws -> Int64 {
        // V0.8 only ever sends true for both; anything else is not a success.
        guard try bool(.ok), try bool(.refreshHistory) else {
            throw ProtocolError.inconsistentData("sync was not confirmed")
        }
        return try uint32(.unixUTC)
    }
}
