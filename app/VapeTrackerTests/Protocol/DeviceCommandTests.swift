import Foundation
import Testing
@testable import VapeTracker

struct DeviceCommandTests {
    @Test(arguments: [
        (DeviceCommand.info, "API INFO\n"),
        (.stats, "API STATS\n"),
        (.clock, "API CLOCK\n"),
        (.config, "API CONFIG\n"),
        (.events(after: 0, limit: 5), "API EVENTS 0 5\n"),
        (.events(after: 4_294_967_295, limit: 1), "API EVENTS 4294967295 1\n"),
        (.acknowledge(through: 11), "API ACK 11\n"),
        (.synchronizeClock(epochSeconds: 1_741_601_400), "API SYNC 1741601400\n"),
        (.setSessionGap(milliseconds: 30_000), "API SET SESSION_GAP_MS 30000\n"),
        (.setSessionGap(milliseconds: 3_600_000), "API SET SESSION_GAP_MS 3600000\n"),
    ])
    func encodesTheExactLiteral(command: DeviceCommand, line: String) throws {
        let data = try command.encoded()
        #expect(String(decoding: data, as: UTF8.self) == line)
        #expect(data.count <= 80) // Firmware buffer: 79 characters plus the terminator.
    }

    @Test(arguments: [
        DeviceCommand.events(after: -1, limit: 5),
        .events(after: 4_294_967_296, limit: 5),
        .events(after: 0, limit: 0),
        .events(after: 0, limit: 6),
        .acknowledge(through: -1),
        .acknowledge(through: 4_294_967_296),
        .synchronizeClock(epochSeconds: 1_577_836_799),
        .synchronizeClock(epochSeconds: 4_102_444_800),
        .setSessionGap(milliseconds: 29_999),
        .setSessionGap(milliseconds: 3_600_001),
    ])
    func rejectsValuesTheFirmwareWouldReject(command: DeviceCommand) {
        #expect(throws: ProtocolError.invalidArgument) { try command.encoded() }
    }
}
