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

    /// Forty days with ten puffs each, one of them a guest's, and a date to look from.
    private func longHistory() async throws -> (SyncEnvironment, now: Date) {
        let environment = try await SyncEnvironment()
        let day: Int64 = 86_400_000
        let first: Int64 = 1_741_561_200_000 // Midnight in Madrid, across a clock change.
        let records = (0..<Int64(400)).map { index in
            PuffRecord(
                eventID: index + 1, bootID: 1, startUptimeMs: nil, durationMs: 1000,
                userMode: index % 10 == 0 ? .guest : .personal,
                time: .synced(epochMs: first + index / 10 * day + index % 10 * 7_200_000)
            )
        }
        _ = try await environment.repository.commit(
            EventPage(
                records: records, nextCursor: 400, hasMore: false,
                bounds: HistoryBounds(oldestEventID: 1, newestEventID: 400, resetID: nil), isCursorBeforeRetained: false
            ),
            requestedAfter: 0, generation: environment.generationID, at: SimulatedAccessory.sampleNow
        )
        return (environment, Date(timeIntervalSince1970: Double(first + 39 * day + day / 2) / 1000))
    }

    @Test(arguments: [1, 7, 10, 25, 400, 1000], [UsagePeriod.today, .last7Days, .last30Days, .all])
    func pagesAddUpToTheWholeHistory(pageSize: Int, period: UsagePeriod) async throws {
        let (environment, now) = try await longHistory()
        var query = query(environment, now: now)
        query.pageSize = pageSize
        let device = environment.deviceID
        for (filter, quality) in [(UserFilter.both, TimeQuality?.none), (.guest, nil), (.both, .backfilled)] {
            let whole = try await query.events(device: device, period: period, filter: filter, quality: quality)
            var paged = try await query.firstPage(device: device, period: period, filter: filter, quality: quality)
            while let next = paged.next {
                let page = try await query.nextPage(device: device, period: period, filter: filter, quality: quality, before: next)
                #expect(page.next.map { $0 < next } ?? true)
                paged.append(page)
            }
            #expect(paged == whole)
        }
    }

    @Test func aPageOnlyReadsWhatItNeeds() async throws {
        let (environment, now) = try await longHistory()
        var query = query(environment, now: now)
        query.pageSize = 25
        let device = environment.deviceID
        let first = try await query.firstPage(device: device, period: .all, filter: .both, quality: nil)
        #expect((25...50).contains(first.days.flatMap(\.events).count))
        var both = first
        both.append(try await query.nextPage(device: device, period: .all, filter: .both, quality: nil, before: try #require(first.next)))
        // Refreshing keeps everything already shown.
        let refreshed = try await query.firstPage(
            device: device, period: .all, filter: .both, quality: nil, through: both.readThrough
        )
        #expect(refreshed.days.starts(with: both.days))
        #expect(refreshed.days.count < 40)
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
