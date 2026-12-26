import Foundation

struct UsageMetrics: Sendable, Hashable {
    let count: Int
    /// Time the vape's LED was on. Not time spent inhaling.
    let totalDurationMs: Int64
    let shortestMs: Int64?
    let longestMs: Int64?

    init(_ records: [PuffRecord]) {
        count = records.count
        totalDurationMs = records.reduce(0) { $0 + $1.durationMs }
        shortestMs = records.map(\.durationMs).min()
        longestMs = records.map(\.durationMs).max()
    }

    /// Nil when there is nothing to average.
    var meanDurationMs: Double? {
        count > 0 ? Double(totalDurationMs) / Double(count) : nil
    }
}

/// Puffs that started in one hour, day, week or month.
struct UsageBin: Sendable, Hashable, Identifiable {
    let dates: Range<Date>
    var personalCount = 0
    var guestCount = 0

    var id: Date { dates.lowerBound }
    var count: Int { personalCount + guestCount }
}

struct UsageSummary: Sendable, Hashable {
    enum BinUnit: Sendable, Hashable {
        case hour, day, week, month

        var component: Calendar.Component {
            switch self {
            case .hour: .hour
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            }
        }
    }

    /// In the whole history this includes events without a date.
    let metrics: UsageMetrics
    let binUnit: BinUnit
    /// Consecutive, including empty ones. Events without a date are never here.
    let bins: [UsageBin]
    let datedCount: Int
    /// Part of `datedCount` whose date was reconstructed.
    let estimatedCount: Int
    /// All events without a date for this user filter, whatever the period.
    let undatedCount: Int

    /// - Parameters:
    ///   - dated: Events with a date. Those outside the period are ignored.
    ///   - undated: Events without one. They cannot be placed in any period.
    init(
        dated: [PuffRecord], undated: [PuffRecord], period: UsagePeriod, filter: UserFilter,
        now: Date, calendar: Calendar
    ) {
        let periodDates = period.dates(now: now, calendar: calendar)
        // Sorted by date and not by ID, because clock corrections can go backwards.
        let events = dated
            .filter { filter.includes($0.userMode) }
            .compactMap { record in record.time.date.map { (date: $0, record: record) } }
            .filter { periodDates?.contains($0.date) ?? true }
            .sorted { $0.date < $1.date }
        let undated = undated.filter { filter.includes($0.userMode) }

        metrics = UsageMetrics(events.map(\.record) + (period == .all ? undated : []))
        datedCount = events.count
        estimatedCount = events.count { $0.record.time.quality == .backfilled }
        undatedCount = undated.count

        // The whole history starts at its first event and reaches today.
        let span = periodDates ?? events.first.map { first in
            first.date..<max(now, events[events.count - 1].date).addingTimeInterval(0.001)
        }
        let unit = Self.binUnit(for: period, span: span, calendar: calendar)
        binUnit = unit
        bins = span.map { Self.bins(over: $0, unit: unit, events: events, calendar: calendar) } ?? []
    }

    private static func binUnit(for period: UsagePeriod, span: Range<Date>?, calendar: Calendar) -> BinUnit {
        switch period {
        case .today: return .hour
        case .last7Days, .last30Days: return .day
        case .all:
            guard let span,
                  let days = calendar.dateComponents([.day], from: span.lowerBound, to: span.upperBound).day
            else { return .day }
            return days <= 31 ? .day : days <= 182 ? .week : .month
        }
    }

    private static func bins(
        over span: Range<Date>, unit: BinUnit, events: [(date: Date, record: PuffRecord)], calendar: Calendar
    ) -> [UsageBin] {
        var bins: [UsageBin] = []
        var start = calendar.dateInterval(of: unit.component, for: span.lowerBound)?.start ?? span.lowerBound
        while start < span.upperBound {
            // Real intervals, so the repeated hour of a clock change gets its own bin.
            guard let end = calendar.dateInterval(of: unit.component, for: start)?.end, end > start else { break }
            bins.append(UsageBin(dates: start..<end))
            start = end
        }
        var index = 0
        for event in events {
            while index < bins.count, event.date >= bins[index].dates.upperBound { index += 1 }
            guard index < bins.count else { break }
            switch event.record.userMode {
            case .personal: bins[index].personalCount += 1
            case .guest: bins[index].guestCount += 1
            }
        }
        return bins
    }
}
