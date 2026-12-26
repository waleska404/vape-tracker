import Foundation
import Testing
@testable import VapeTracker

struct ExportTests {
    private let deviceID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let generationID = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    private func row(_ time: EventTime, uptime: Int64? = 20_000, zone: String = "Europe/Madrid") -> [String] {
        let event = PuffEvent(
            deviceID: deviceID, generationID: generationID,
            record: PuffRecord(
                eventID: 8, bootID: 3, startUptimeMs: uptime, durationMs: 2000, userMode: .guest, time: time
            ),
            source: .device, importedAt: .now, lastUpdatedAt: .now
        )
        let lines = CSVExport.text(for: [event], timeZone: TimeZone(identifier: zone)!).components(separatedBy: "\r\n")
        #expect(lines.count == 3 && lines[2].isEmpty)
        return lines[1].components(separatedBy: ",")
    }

    @Test func writesEveryColumn() {
        #expect(CSVExport.text(for: [], timeZone: .gmt) == "device_local_id,generation_id,event_id,boot_id,start_ms,unix_utc,datetime_utc,datetime_local,time_quality,duration_ms,user,source\r\n")
        #expect(row(.synced(epochMs: 1_741_600_800_125)) == [
            deviceID.uuidString, generationID.uuidString, "8", "3", "20000", "1741600800.125",
            "2025-03-10T10:00:00.125Z", "2025-03-10T11:00:00.125+01:00", "SYNCED", "2000", "GUEST", "device",
        ])
    }

    @Test func leavesUnknownValuesEmpty() {
        let row = row(.unknown, uptime: nil)
        #expect(row.count == 12)
        #expect(row[4...8] == ["", "", "", "", "UNKNOWN"])
    }

    @Test(arguments: [
        (Int64(1_761_438_600_007), "Europe/Madrid", "2025-10-26T02:30:00.007+02:00"),
        (1_761_442_200_007, "Europe/Madrid", "2025-10-26T02:30:00.007+01:00"),
        (1_741_600_800_999, "America/St_Johns", "2025-03-10T07:30:00.999-02:30"),
        (1_741_561_200_000, "Asia/Kolkata", "2025-03-10T04:30:00.000+05:30"),
    ])
    func writesTheLocalOffset(epochMs: Int64, zone: String, local: String) {
        #expect(row(.backfilled(epochMs: epochMs), zone: zone)[7] == local)
    }

    @Test func neverLosesAMillisecond() {
        for millisecond in Int64(0)..<1000 {
            let row = row(.synced(epochMs: 1_741_600_800_000 + millisecond))
            let suffix = String(1000 + millisecond).dropFirst()
            #expect(row[5] == "1741600800.\(suffix)" && row[6] == "2025-03-10T10:00:00.\(suffix)Z")
        }
    }

    @Test func exportsTheChosenEventsInOrder() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let service = ExportService(
            repository: environment.repository, now: { SimulatedAccessory.sampleNow },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
                return calendar
            },
            directory: directory
        )
        let profile = try #require(try await environment.repository.profile(environment.deviceID))
        let before = try await environment.generation
        func ids(_ period: UsagePeriod, _ filter: UserFilter, _ quality: TimeQuality?) async throws -> [String] {
            let export = try await service.export(profile, period: period, filter: filter, quality: quality)
            let rows = try String(contentsOf: export.url, encoding: .utf8).components(separatedBy: "\r\n").dropFirst().dropLast()
            #expect(export.eventCount == rows.count)
            #expect(export.url.lastPathComponent == "vape-tracker-demo-2025-03-10.csv")
            return rows.map { $0.components(separatedBy: ",")[2] }
        }
        #expect(try await ids(.all, .both, nil) == ["2", "3", "4", "5", "6", "8", "9", "10", "11"])
        #expect(try await ids(.today, .personal, nil) == ["8", "9"])
        #expect(try await ids(.all, .guest, .unknown) == ["5", "6"])
        #expect(try await ids(.all, .both, .backfilled) == [])
        #expect(try await environment.generation == before)

        try service.removeFiles()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
