import Foundation
import Testing
@testable import VapeTracker

struct HistoryQueryTests {
    private func query(_ environment: SyncEnvironment, now: Date = SimulatedAccessory.sampleNow) -> HistoryQuery {
        HistoryQuery(
            repository: environment.repository, now: { now },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
                return calendar
            }
        )
    }

    private func ids(_ sessions: [PuffSession]) -> [[Int64]] {
        sessions.map { $0.entries.map(\.event.record.eventID) }
    }

    @Test func listsEventsByDayAndFilter() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let query = query(environment), device = environment.deviceID

        let all = try await query.events(device: device, period: .all, filter: .both, quality: nil)
        #expect(all.days.map { $0.events.map(\.record.eventID) } == [[11, 10, 9, 8]])
        #expect(all.undated.map(\.record.eventID) == [6, 5, 4, 3, 2])
        #expect(all.hiddenUndatedCount == 0)

        let today = try await query.events(device: device, period: .today, filter: .personal, quality: nil)
        #expect(today.days.flatMap(\.events).map(\.record.eventID) == [9, 8])
        #expect(today.undated.isEmpty && today.hiddenUndatedCount == 3)

        let undated = try await query.events(device: device, period: .today, filter: .guest, quality: .unknown)
        #expect(undated.days.isEmpty && undated.undated.map(\.record.eventID) == [6, 5])
        let estimated = try await query.events(device: device, period: .all, filter: .both, quality: .backfilled)
        #expect(estimated == EventHistory(days: [], undated: [], hiddenUndatedCount: 0))
    }

    @Test(arguments: [nil, Int64(300_000), 600_000])
    func theSampleHasFourSessions(gapOverrideMs: Int64?) async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let query = query(environment), device = environment.deviceID
        let all = try await query.sessions(device: device, period: .all, filter: .both, gapOverrideMs: gapOverrideMs)
        #expect(ids(all.days.flatMap(\.sessions)) == [[10, 11], [8, 9]])
        #expect(ids(all.undated) == [[5, 6], [2, 3, 4]])
        #expect(all.count == 4 && all.gapMs == gapOverrideMs ?? 300_000)

        let personal = try await query.sessions(device: device, period: .all, filter: .personal, gapOverrideMs: gapOverrideMs)
        #expect(personal.count == 2)
        let today = try await query.sessions(device: device, period: .today, filter: .both, gapOverrideMs: gapOverrideMs)
        #expect(today.count == 2 && today.undated.isEmpty)
    }

    @Test func usesTheGapOfTheAccessory() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        _ = try await environment.coordinator.setSessionGap(milliseconds: 600_000)
        let query = query(environment)
        let sessions = try await query.sessions(device: environment.deviceID, period: .all, filter: .both, gapOverrideMs: nil)
        #expect(sessions.gapMs == 600_000)
        let split = try await query.sessions(device: environment.deviceID, period: .all, filter: .both, gapOverrideMs: 10_000)
        #expect(ids(split.days.flatMap(\.sessions)) == [[10, 11], [9], [8]])
        #expect(ids(split.undated) == [[5, 6], [4], [2, 3]])
    }

    @Test func knowsTheGapBeforeEachEvent() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let query = query(environment)
        var gaps: [Int64?] = []
        for event in try await environment.repository.events(generation: environment.generationID) {
            let context = try await query.context(of: event, gapOverrideMs: nil)
            gaps.append(context.gapMs)
            #expect(context.session?.entries.contains { $0.id == event.id } == true)
        }
        #expect(gaps == [nil, 8750, 12_650, 24_100, 9000, nil, 13_500, 27_770, 5383])
    }

    @Test func aSessionAcrossMidnightBelongsToTheDayItStarts() async throws {
        // Midnight in Madrid.
        let midnight: Int64 = 1_741_561_200_000
        var accessory = SimulatedAccessory(poweredOnAtMs: midnight - 600_000)
        accessory.synchronizeClock(epochSeconds: (midnight - 600_000) / 1000)
        for offset: Int64 in [-60_000, 60_000, 3_600_000] {
            accessory.recordPuff(atMs: midnight + offset, durationMs: 1000, by: .personal)
        }
        let environment = try await SyncEnvironment(accessory: accessory)
        _ = try await environment.coordinator.sync()
        let query = query(environment)
        let today = try await query.sessions(device: environment.deviceID, period: .today, filter: .both, gapOverrideMs: nil)
        #expect(ids(today.days.flatMap(\.sessions)) == [[4]])
        let week = try await query.sessions(device: environment.deviceID, period: .last7Days, filter: .both, gapOverrideMs: nil)
        #expect(week.days.map { ids($0.sessions) } == [[[4]], [[2, 3]]])
    }
}
