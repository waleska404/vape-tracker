import Foundation
import Testing
@testable import VapeTracker

struct UsageSummaryTests {
    // MARK: Helpers

    private func calendar(_ timeZone: String = "Europe/Madrid", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        calendar.firstWeekday = firstWeekday
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    private func puff(
        _ text: String?, duration: Int64 = 1000, by userMode: UserMode = .personal, estimated: Bool = false
    ) -> PuffRecord {
        let epochMs = text.map { Int64(date($0).timeIntervalSince1970 * 1000) }
        let time: EventTime = epochMs.map { estimated ? .backfilled(epochMs: $0) : .synced(epochMs: $0) } ?? .unknown
        return PuffRecord(eventID: 1, bootID: 1, startUptimeMs: 0, durationMs: duration, userMode: userMode, time: time)
    }

    private func summary(
        _ dated: [PuffRecord], undated: [PuffRecord] = [], period: UsagePeriod = .today,
        filter: UserFilter = .both, now: String, calendar: Calendar? = nil
    ) -> UsageSummary {
        UsageSummary(
            dated: dated, undated: undated, period: period, filter: filter,
            now: date(now), calendar: calendar ?? self.calendar()
        )
    }

    // MARK: Metrics

    @Test func computesMetrics() {
        let metrics = UsageMetrics([puff(nil, duration: 1000), puff(nil, duration: 2500), puff(nil, duration: 1501)])
        #expect(metrics.count == 3)
        #expect(metrics.totalDurationMs == 5001)
        #expect(metrics.meanDurationMs == 1667)
        #expect(metrics.shortestMs == 1000 && metrics.longestMs == 2500)
    }

    @Test func hasNoAverageWithoutEvents() {
        let metrics = UsageMetrics([])
        #expect(metrics.count == 0 && metrics.totalDurationMs == 0)
        #expect(metrics.meanDurationMs == nil && metrics.shortestMs == nil && metrics.longestMs == nil)
    }

    @Test func addsDurationsBeyond32Bits() {
        let longest = Int64(UInt32.max)
        #expect(UsageMetrics([puff(nil, duration: longest), puff(nil, duration: longest)]).totalDurationMs == longest * 2)
    }

    // MARK: Periods

    @Test func periodsAreWholeLocalDays() throws {
        let now = date("2025-03-10T10:00:00Z")
        let today = try #require(UsagePeriod.today.dates(now: now, calendar: calendar()))
        #expect(today == date("2025-03-09T23:00:00Z")..<date("2025-03-10T23:00:00Z"))
        let week = try #require(UsagePeriod.last7Days.dates(now: now, calendar: calendar()))
        #expect(week == date("2025-03-03T23:00:00Z")..<date("2025-03-10T23:00:00Z"))
        #expect(UsagePeriod.all.dates(now: now, calendar: calendar()) == nil)
        let tokyo = try #require(UsagePeriod.today.dates(now: now, calendar: calendar("Asia/Tokyo")))
        #expect(tokyo == date("2025-03-09T15:00:00Z")..<date("2025-03-10T15:00:00Z"))
    }

    @Test func assignsAPuffToTheDayItStarts() {
        let events = [
            puff("2025-03-09T22:59:59Z", duration: 5000), // Ends today.
            puff("2025-03-09T23:00:00Z"),
            puff("2025-03-10T22:59:59Z", duration: 5000), // Ends tomorrow.
            puff("2025-03-10T23:00:00Z"),
        ]
        let summary = summary(events, now: "2025-03-10T10:00:00Z")
        #expect(summary.metrics.count == 2)
        #expect(summary.bins.first?.count == 1 && summary.bins.last?.count == 1)
    }

    @Test func daysAreNotAlways24Hours() {
        // Clocks go forward on 30 March and back on 26 October.
        let spring = summary([puff("2025-03-30T01:30:00Z")], now: "2025-03-30T10:00:00Z")
        #expect(spring.bins.count == 23)
        #expect(spring.bins[2].count == 1) // 03:30, right after 01:59.

        let autumn = summary(
            [puff("2025-10-26T00:30:00Z"), puff("2025-10-26T01:30:00Z")], now: "2025-10-26T10:00:00Z"
        )
        #expect(autumn.bins.count == 25)
        #expect(autumn.bins[2].count == 1 && autumn.bins[3].count == 1) // 02:30 twice.

        let month = summary([puff("2025-03-29T23:00:00Z"), puff("2025-03-30T21:59:59Z")], period: .last30Days, now: "2025-04-05T10:00:00Z")
        #expect(month.bins.count == 30)
        #expect(month.bins.first { $0.dates.lowerBound == date("2025-03-29T23:00:00Z") }?.count == 2)
    }

    @Test func includesLeapDay() {
        let summary = summary([puff("2024-02-29T12:00:00Z")], period: .last7Days, now: "2024-03-01T12:00:00Z")
        #expect(summary.bins.map(\.count) == [0, 0, 0, 0, 0, 1, 0])
    }

    // MARK: Filters and missing dates

    @Test func filtersByUser() {
        let events = [
            puff("2025-03-10T08:00:00Z", duration: 100), puff("2025-03-10T08:10:00Z", duration: 200, by: .guest),
            puff("2025-03-10T09:00:00Z", duration: 400),
        ]
        let undated = [puff(nil), puff(nil, by: .guest), puff(nil, by: .guest)]
        func result(_ filter: UserFilter) -> UsageSummary {
            summary(events, undated: undated, filter: filter, now: "2025-03-10T10:00:00Z")
        }
        #expect(result(.personal).metrics.totalDurationMs == 500 && result(.personal).undatedCount == 1)
        #expect(result(.guest).metrics.totalDurationMs == 200 && result(.guest).undatedCount == 2)
        #expect(result(.both).metrics.totalDurationMs == 700 && result(.both).undatedCount == 3)
        #expect(result(.both).bins[9].personalCount == 1 && result(.both).bins[9].guestCount == 1)
    }

    @Test func undatedEventsOnlyCountInTheWholeHistory() {
        let dated = [puff("2025-03-10T08:00:00Z", estimated: true)], undated = [puff(nil), puff(nil)]
        for period in UsagePeriod.allCases {
            let summary = summary(dated, undated: undated, period: period, now: "2025-03-10T10:00:00Z")
            #expect(summary.metrics.count == (period == .all ? 3 : 1))
            #expect(summary.bins.map(\.count).reduce(0, +) == 1)
            #expect(summary.datedCount == 1 && summary.estimatedCount == 1 && summary.undatedCount == 2)
        }
    }

    @Test func aHistoryWithoutDatesHasNoChart() {
        let summary = summary([], undated: [puff(nil)], period: .all, now: "2025-03-10T10:00:00Z")
        #expect(summary.metrics.count == 1 && summary.bins.isEmpty)
    }

    // MARK: Whole history

    @Test(arguments: [
        ("2025-03-10T08:00:00Z", UsageSummary.BinUnit.day, 1),
        ("2025-02-20T08:00:00Z", .day, 19),
        ("2025-01-01T08:00:00Z", .week, 11),
        ("2024-03-01T08:00:00Z", .month, 13),
    ])
    func groupsTheWholeHistoryByItsLength(first: String, unit: UsageSummary.BinUnit, bins: Int) {
        let summary = summary([puff(first)], period: .all, now: "2025-03-10T10:00:00Z")
        #expect(summary.binUnit == unit)
        #expect(summary.bins.count == bins)
        #expect(summary.bins.first?.count == 1)
        #expect(summary.bins.last?.dates.contains(date("2025-03-10T10:00:00Z")) == true)
    }

    @Test func weeksFollowTheCalendar() {
        let events = [puff("2025-01-05T12:00:00Z"), puff("2025-01-06T12:00:00Z")] // Sunday and Monday.
        #expect(summary(events, period: .all, now: "2025-03-10T10:00:00Z").bins.prefix(2).map(\.count) == [1, 1])
        let american = calendar("America/New_York", firstWeekday: 1)
        #expect(summary(events, period: .all, now: "2025-03-10T10:00:00Z", calendar: american).bins.first?.count == 2)
    }

    @Test func keepsEventsDatedAfterNow() {
        // The accessory's clock may be slightly ahead of the phone's.
        let summary = summary([puff("2025-03-12T08:00:00Z")], period: .all, now: "2025-03-10T10:00:00Z")
        #expect(summary.bins.map(\.count).reduce(0, +) == 1)
    }
}
