import Foundation
import Testing
@testable import VapeTracker

struct UsageReportTests {
    private func query(_ environment: SyncEnvironment, now: Date = SimulatedAccessory.sampleNow) -> UsageReportQuery {
        UsageReportQuery(
            repository: environment.repository, now: { now },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
                return calendar
            }
        )
    }

    @Test func summarizesTheSampleCapture() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let query = query(environment)

        for (filter, count, totalMs, todayCount, todayMs, undated) in [
            (UserFilter.personal, 5, 8250, 2, 3750, 3), (.guest, 4, 9350, 2, 3850, 2), (.both, 9, 17_600, 4, 7600, 5),
        ] as [(UserFilter, Int, Int64, Int, Int64, Int)] {
            let all = try await query.report(device: environment.deviceID, period: .all, filter: filter, gapOverrideMs: nil).summary
            #expect(all.metrics.count == count && all.metrics.totalDurationMs == totalMs)
            #expect(all.undatedCount == undated)
            let today = try await query.report(device: environment.deviceID, period: .today, filter: filter, gapOverrideMs: nil).summary
            #expect(today.metrics.count == todayCount && today.metrics.totalDurationMs == todayMs)
            #expect(today.bins[11].count == todayCount) // 11:00 in Madrid.
            #expect(today.undatedCount == undated)
        }
        let report = try await query.report(device: environment.deviceID, period: .all, filter: .personal, gapOverrideMs: nil)
        #expect(report.historyStart == EventTime.synced(epochMs: 1_741_600_800_125).date)
        #expect(report.summary.metrics.meanDurationMs == 1650)
        #expect(report.sessionCount == 2)
    }

    @Test func includesArchivedGenerationsButNotOtherProfiles() async throws {
        let environment = try await SyncEnvironment()
        let other = try await SyncEnvironment(repository: environment.repository)
        _ = try await environment.coordinator.sync()
        try await environment.repository.startGeneration(
            DeviceGeneration(id: UUID(), deviceID: environment.deviceID, createdAt: SimulatedAccessory.sampleNow)
        )
        let archived = try await query(environment).report(device: environment.deviceID, period: .all, filter: .both, gapOverrideMs: nil)
        #expect(archived.summary.metrics.count == 9)
        let empty = try await query(environment).report(device: other.deviceID, period: .all, filter: .both, gapOverrideMs: nil)
        #expect(empty.summary.metrics.count == 0 && empty.historyStart == nil)
    }

    @Test func aPeriodWithoutEventsIsEmpty() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let later = SimulatedAccessory.sampleNow.addingTimeInterval(86_400 * 10)
        let report = try await query(environment, now: later)
            .report(device: environment.deviceID, period: .last7Days, filter: .both, gapOverrideMs: nil)
        #expect(report.summary.metrics.count == 0)
        #expect(report.summary.bins.count == 7)
        #expect(report.historyStart != nil)
    }
}
