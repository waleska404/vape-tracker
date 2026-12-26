import Foundation
import Testing
@testable import VapeTracker

struct SessionBuilderTests {
    private let deviceID = UUID()
    private let generationID = UUID()

    private func event(
        _ id: Int64, uptime: Int64? = nil, epoch: Int64? = nil, duration: Int64 = 1000,
        boot: Int64 = 1, by userMode: UserMode = .personal
    ) -> PuffEvent {
        PuffEvent(
            deviceID: deviceID, generationID: generationID,
            record: PuffRecord(
                eventID: id, bootID: boot, startUptimeMs: uptime, durationMs: duration, userMode: userMode,
                time: epoch.map { .synced(epochMs: $0) } ?? .unknown
            ),
            source: .device, importedAt: .distantPast, lastUpdatedAt: .distantPast
        )
    }

    private func groups(_ events: [PuffEvent], gapMs: Int64 = 300_000) -> [[Int64]] {
        SessionBuilder.sessions(from: events, gapMs: gapMs, mayHaveLostEvents: false)
            .map { $0.entries.map(\.event.record.eventID) }
    }

    @Test(arguments: [(Int64(299_999), 1), (300_000, 2), (300_001, 2)])
    func splitsWhenTheGapReachesTheLimit(gap: Int64, count: Int) {
        #expect(groups([event(1, uptime: 0), event(2, uptime: 1000 + gap)]).count == count)
    }

    @Test func splitsOnRestartAndUserChange() {
        #expect(groups([event(1, uptime: 0, boot: 1), event(2, uptime: 5000, boot: 2)]) == [[1], [2]])
        // Guests in between do not let the personal sessions join.
        let mixed = [event(1, uptime: 0), event(2, uptime: 5000, by: .guest), event(3, uptime: 10_000)]
        #expect(groups(mixed) == [[1], [2], [3]])
        #expect(mixed[1].record.gap(since: mixed[0].record) == 4000)
    }

    @Test func prefersUptimeOverDates() {
        // The clock was moved back an hour between both.
        let events = [event(1, uptime: 0, epoch: 7_200_000), event(2, uptime: 5000, epoch: 3_600_000)]
        #expect(groups(events) == [[1, 2]])
    }

    @Test func fallsBackToDates() {
        #expect(groups([event(1, epoch: 1_000_000), event(2, uptime: 9, epoch: 1_005_000)]) == [[1, 2]])
        #expect(event(2, epoch: 1_005_000).record.gap(since: event(1, epoch: 1_000_000).record) == 4000)
        // Overlapping or missing dates cannot be compared.
        #expect(event(2, epoch: 1_000_500).record.gap(since: event(1, epoch: 1_000_000).record) == nil)
        #expect(groups([event(1, epoch: 1_000_000), event(2)]) == [[1], [2]])
    }

    @Test func survivesTheUptimeWrap() {
        let wrap: Int64 = 1 << 32
        #expect(event(2, uptime: 4000).record.gap(since: event(1, uptime: wrap - 2000).record) == 5000)
        #expect(event(2, uptime: 1000).record.gap(since: event(1, uptime: wrap - 500).record) == 500)
        // More than half a turn could also be a negative gap.
        #expect(event(2, uptime: 500).record.gap(since: event(1, uptime: 0).record) == nil)
        #expect(event(2, uptime: 1000 + wrap / 2 - 1).record.gap(since: event(1, uptime: 0).record) == wrap / 2 - 1)
        #expect(event(2, uptime: 1000 + wrap / 2).record.gap(since: event(1, uptime: 0).record) == nil)
    }

    @Test func ordersByIDAndMeasuresTheSession() throws {
        let events = [event(3, uptime: 20_000, duration: 500), event(1, uptime: 5000), event(2, uptime: 8000, duration: 2000)]
        let session = try #require(SessionBuilder.sessions(from: events, gapMs: 300_000, mayHaveLostEvents: false).first)
        #expect(session.entries.map(\.offsetMs) == [0, 3000, 15_000])
        #expect(session.entries.map(\.gapMs) == [nil, 2000, 10_000])
        #expect(session.durationMs == 15_500 && session.activeMs == 3500)
        #expect(!session.isPossiblyPartial)
    }

    @Test func marksSessionsThatMayBeIncomplete() {
        func partial(_ ids: [Int64], lost: Bool) -> [Bool] {
            let events = ids.map { event($0, uptime: $0 * 1_000_000) }
            return SessionBuilder.sessions(from: events, gapMs: 300_000, mayHaveLostEvents: lost).map(\.isPossiblyPartial)
        }
        #expect(partial([1, 2, 5, 6], lost: false) == [false, false, false, false])
        #expect(partial([1, 2, 5, 6], lost: true) == [false, true, true, false])
        #expect(partial([4, 5], lost: false) == [true, false])
        #expect(SessionBuilder.sessions(from: [], gapMs: 1, mayHaveLostEvents: true).isEmpty)
    }
}
