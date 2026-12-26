import Foundation
import Testing
@testable import VapeTracker

struct SimulatedAccessoryTests {
    private func events(_ accessory: inout SimulatedAccessory) throws -> [PuffRecord] {
        var records: [PuffRecord] = []
        var cursor: Int64 = 0
        while true {
            let lines = accessory.respond(to: "API EVENTS \(cursor) 5")
            let messages = try lines.map { try DeviceMessage(jsonLine: Data($0.utf8)) }
            guard case .eventsEnd(let end) = messages.last else { throw ProtocolError.unexpectedResponse }
            let page = try end.page(
                records: messages.compactMap { if case .event(let record) = $0 { record } else { nil } },
                after: cursor, limit: 5
            )
            records += page.records
            cursor = page.nextCursor
            if !page.hasMore { return records }
        }
    }

    @Test func reproducesTheSampleCapture() {
        var accessory = SimulatedAccessory.sample()
        accessory.advance(toMs: 1_741_601_400_000)
        #expect(accessory.respond(to: "API CLOCK") == [SampleCapture.clockUnsynced])
        #expect(accessory.respond(to: "API SYNC 1741601400") == [SampleCapture.sync])
        accessory.advance(toMs: 1_741_601_400_255)
        for command in [
            "API INFO", "API STATS", "API CLOCK", "API EVENTS 0 5", "API EVENTS 6 5", "API ACK 11",
            "API EVENTS 11 5", "API SET SESSION_GAP_MS 600000", "API CONFIG",
        ] {
            #expect(accessory.respond(to: command) == SampleCapture.respond(to: command), "\(command)")
        }
    }

    @Test(arguments: [
        ("API EVENTS 13 5", "CURSOR_AHEAD"), ("API EVENTS 0 6", "INVALID_ARGUMENT"), ("API EVENTS 0", "INVALID_ARGUMENT"),
        ("API EVENTS 4294967296 5", "INVALID_ARGUMENT"), ("API ACK 13", "INVALID_CURSOR"), ("API ACK x", "INVALID_CURSOR"),
        ("API SYNC 1577836799", "INVALID_EPOCH"), ("API SYNC 1", "INVALID_EPOCH"),
        ("API SET SESSION_GAP_MS 29999", "INVALID_ARGUMENT"), ("API RESET", "UNKNOWN_COMMAND"),
    ])
    func rejectsInvalidCommands(command: String, code: String) {
        var accessory = SimulatedAccessory.sample()
        #expect(accessory.respond(to: command) == [SampleCapture.error(code)])
    }

    @Test func answersBusyWhileDetecting() {
        var accessory = SimulatedAccessory.sample()
        accessory.isDetecting = true
        #expect(accessory.respond(to: "API INFO") == [SampleCapture.error("BUSY")])
    }

    @Test func aLateSyncOnlyDatesItsOwnPowerOn() throws {
        var accessory = SimulatedAccessory(poweredOnAtMs: 1_741_600_000_000)
        accessory.recordPuff(atMs: 1_741_600_001_000, durationMs: 1000, by: .personal)
        accessory.reboot(atMs: 1_741_600_100_000)
        accessory.recordPuff(atMs: 1_741_600_105_000, durationMs: 1000, by: .personal)
        accessory.advance(toMs: 1_741_600_110_000)
        accessory.synchronizeClock(epochSeconds: 1_741_600_110)
        #expect(try events(&accessory).map(\.time) == [.unknown, .backfilled(epochMs: 1_741_600_105_000)])
    }

    @Test func rotationForgetsEventsAndAnchors() throws {
        var accessory = SimulatedAccessory(poweredOnAtMs: 1_741_600_000_000, slotCount: 3)
        accessory.synchronizeClock(epochSeconds: 1_741_600_000)
        for index: Int64 in 1...4 {
            accessory.recordPuff(atMs: 1_741_600_000_000 + index * 10_000, durationMs: 1000, by: .personal)
        }
        let records = try events(&accessory)
        #expect(records.map(\.eventID) == [3, 4, 5])
        #expect(records.allSatisfy { $0.startUptimeMs == nil && $0.time.quality == .synced })
    }

    @Test func demoIsReproducibleAndCoversEveryCase() throws {
        for hour in 0..<24 {
            let date = Date(timeIntervalSince1970: 1_741_564_800 + Double(hour) * 3600)
            var first = SimulatedAccessory.demo(endingAt: date), second = SimulatedAccessory.demo(endingAt: date)
            let records = try events(&first)
            #expect(try records == events(&second))
            #expect(Set(records.map(\.time.quality)) == Set(TimeQuality.allCases))
            #expect(Set(records.map(\.userMode)) == Set(UserMode.allCases))
            #expect(records.compactMap(\.time.epochMs).allSatisfy { $0 < Int64(date.timeIntervalSince1970 * 1000) })
            let endings = records.compactMap { record in record.time.epochMs.map { ($0, $0 + record.durationMs) } }
            #expect(endings.contains { $0 / 86_400_000 != $1 / 86_400_000 }, "one crosses midnight")
            #expect(records.count > 25 && records.count < 100)
        }
    }
}
