import Foundation
import Testing
@testable import VapeTracker

struct DeviceMessageTests {
    private func decode(_ line: String) throws -> DeviceMessage {
        try DeviceMessage(jsonLine: Data(line.utf8))
    }

    private func isInconsistent(_ line: String) -> Bool {
        do {
            _ = try decode(line)
            return false
        } catch ProtocolError.inconsistentData {
            return true
        } catch {
            return false
        }
    }

    private func event(
        id: String = "8", start: String = "100000", unix: String = "1741600800.125",
        quality: String = "SYNCED", duration: String = "2000", user: String = "PERSONAL"
    ) -> String {
        #"{"type":"event","id":\#(id),"boot_id":3,"start_ms":\#(start),"unix_utc":\#(unix),"time_quality":"\#(quality)","duration_ms":\#(duration),"user":"\#(user)"}"#
    }

    // MARK: Golden messages

    @Test func decodesInfo() throws {
        #expect(try decode(SampleCapture.info) == .info(DeviceInfo(
            protocolVersion: 1, firmwareVersion: "0.8", hardwareID: nil, board: "ARDUINO_MEGA_2560",
            bootID: 4, isClockSynced: true, recordSlots: 99, retainedEventCount: 9,
            bounds: HistoryBounds(oldestEventID: 2, newestEventID: 11, resetID: nil),
            lastRecordID: 12, maxPageSize: 5
        )))
    }

    @Test func decodesInfoOfAnEmptyDevice() throws {
        let line = #"{"type":"info","protocol":1,"firmware":"0.8","device_id":null,"board":"ARDUINO_MEGA_2560","boot_id":1,"clock_synced":false,"record_slots":99,"events_retained":0,"oldest_id":null,"newest_id":null,"reset_id":3,"last_record_id":3,"max_page":5}"#
        guard case .info(let info) = try decode(line) else { Issue.record("not info"); return }
        #expect(info.bounds == HistoryBounds(oldestEventID: nil, newestEventID: nil, resetID: 3))
    }

    @Test func decodesTheRemainingTypes() throws {
        #expect(try decode(SampleCapture.stats) == .stats(DeviceStats(
            personalCount: 5, guestCount: 4, personalDurationMs: 8250, guestDurationMs: 9350, currentMode: .personal
        )))
        #expect(try decode(SampleCapture.clock) == .clock(.synced(epochMs: 1_741_601_400_255)))
        #expect(try decode(SampleCapture.clockUnsynced) == .clock(.unsynced))
        #expect(try decode(SampleCapture.config) == .config(DeviceConfiguration(
            sessionGapMs: 600_000, allowedSessionGapMs: 30_000...3_600_000
        )))
        #expect(try decode(SampleCapture.ack) == .acknowledgement(CursorAcknowledgement(
            receivedCursor: 11, highestCursor: 11, isPersistent: false
        )))
        #expect(try decode(SampleCapture.sync) == .clockSynchronized(epochSeconds: 1_741_601_400))
        #expect(try decode(SampleCapture.emptyPage) == .eventsEnd(EventsEnd(
            returned: 0, nextCursor: 11, hasMore: false,
            bounds: HistoryBounds(oldestEventID: 2, newestEventID: 11, resetID: nil), isCursorBeforeRetained: false
        )))
    }

    @Test(arguments: [
        ("BUSY", DeviceErrorCode.busy), ("INVALID_ARGUMENT", .invalidArgument), ("CURSOR_AHEAD", .cursorAhead),
        ("INVALID_CURSOR", .invalidCursor), ("INVALID_EPOCH", .invalidEpoch), ("STORAGE_ERROR", .storageError),
        ("UNKNOWN_COMMAND", .unknownCommand), ("FUTURE_CODE", .other("FUTURE_CODE")),
    ])
    func decodesErrorCodes(raw: String, code: DeviceErrorCode) throws {
        #expect(try decode(SampleCapture.error(raw)) == .error(code))
    }

    // MARK: Events

    @Test func roundsSecondsToExactMilliseconds() throws {
        for fraction in 0..<1000 {
            let line = event(unix: "4102444799." + String(format: "%03d", fraction))
            guard case .event(let record) = try decode(line) else { Issue.record("not an event"); return }
            #expect(record.time == .synced(epochMs: 4_102_444_799_000 + Int64(fraction)))
        }
    }

    @Test func decodesEventVariants() throws {
        #expect(try decode(event(start: "null", duration: "0", user: "GUEST")) == .event(PuffRecord(
            eventID: 8, bootID: 3, startUptimeMs: nil, durationMs: 0, userMode: .guest,
            time: .synced(epochMs: 1_741_600_800_125)
        )))
        #expect(try decode(event(start: "4294967295", quality: "BACKFILLED", duration: "4294967295")) == .event(PuffRecord(
            eventID: 8, bootID: 3, startUptimeMs: 4_294_967_295, durationMs: 4_294_967_295, userMode: .personal,
            time: .backfilled(epochMs: 1_741_600_800_125)
        )))
    }

    @Test func rejectsContradictoryEvents() {
        #expect(isInconsistent(event(id: "0")))
        #expect(isInconsistent(event(quality: "UNKNOWN")))
        #expect(isInconsistent(event(unix: "null", quality: "SYNCED")))
        #expect(isInconsistent(event(unix: "null", quality: "BACKFILLED")))
        #expect(isInconsistent(event(unix: "0")))
        #expect(isInconsistent(event(unix: "-1.5")))
        #expect(isInconsistent(event(unix: "1741600800125"))) // Milliseconds sent as seconds.
        #expect(isInconsistent(event(quality: "GUESSED")))
        #expect(isInconsistent(event(user: "OTHER")))
    }

    @Test func rejectsMalformedFields() {
        let lines = [
            event(id: "-1"), event(id: "4294967296"), event(id: "1.5"), event(id: "null"), event(id: "\"8\""),
            event(start: "-1"), event(duration: "4294967296"), event(duration: "null"),
            event().replacingOccurrences(of: #""unix_utc":1741600800.125,"#, with: ""),
            event().replacingOccurrences(of: #""start_ms":100000,"#, with: ""),
            #"{"id":8}"#, #"{"type":7}"#, #"{"type":"event""#, "{}", "{Puff}",
        ]
        for line in lines {
            #expect(throws: ProtocolError.malformedMessage, "\(line)") { try decode(line) }
        }
    }

    // MARK: Compatibility

    @Test func toleratesExtraFieldsAndUnknownTypes() throws {
        let extended = SampleCapture.stats.replacingOccurrences(of: "}", with: #","future":{"ñ":[1]}}"#)
        #expect(try decode(extended) == decode(SampleCapture.stats))
        #expect(try decode(#"{"type":"future","id":1}"#) == .unknown(type: "future"))
    }

    @Test func reportsAnotherProtocolVersionEvenIfItsFieldsDiffer() {
        #expect(throws: ProtocolError.unsupportedProtocolVersion(2)) {
            try decode(#"{"type":"info","protocol":2,"capabilities":[]}"#)
        }
    }

    @Test func rejectsContradictoryStatusMessages() {
        #expect(isInconsistent(#"{"type":"clock","synced":true,"unix_utc":null}"#))
        #expect(isInconsistent(#"{"type":"clock","synced":false,"unix_utc":1741601400.255}"#))
        #expect(isInconsistent(#"{"type":"sync","ok":false,"unix_utc":1741601400,"refresh_history":true}"#))
        #expect(isInconsistent(SampleCapture.config.replacingOccurrences(of: "600000,", with: "1000,")))
        #expect(isInconsistent(SampleCapture.info.replacingOccurrences(of: #""oldest_id":2"#, with: #""oldest_id":null"#)))
        #expect(isInconsistent(SampleCapture.info.replacingOccurrences(of: #""oldest_id":2"#, with: #""oldest_id":12"#)))
        #expect(isInconsistent(SampleCapture.info.replacingOccurrences(of: #""events_retained":9"#, with: #""events_retained":0"#)))
        #expect(isInconsistent(SampleCapture.info.replacingOccurrences(of: #""last_record_id":12"#, with: #""last_record_id":10"#)))
        #expect(isInconsistent(SampleCapture.info.replacingOccurrences(of: #""max_page":5"#, with: #""max_page":0"#)))
    }
}
