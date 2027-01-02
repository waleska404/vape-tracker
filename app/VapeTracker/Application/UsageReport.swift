import Foundation

struct UsageReport: Sendable, Hashable {
    let period: UsagePeriod
    let filter: UserFilter
    let summary: UsageSummary
    /// Sessions that start in the period.
    let sessionCount: Int
    /// Date of the oldest dated event in the app. Earlier empty days mean no data, not
    /// necessarily no use.
    let historyStart: Date?
}

/// Reads and summarizes a profile's history, across all its generations.
struct UsageReportQuery: Sendable {
    let repository: any EventRepository
    let now: @Sendable () -> Date
    let calendar: @Sendable () -> Calendar

    func report(
        device id: UUID, period: UsagePeriod, filter: UserFilter, gapOverrideMs: Int64?
    ) async throws -> UsageReport {
        let now = now()
        let calendar = calendar()
        let dates = period.dates(now: now, calendar: calendar)
        let history = HistoryQuery(repository: repository, now: self.now, calendar: self.calendar)
        // Read once: metrics and sessions use the same events.
        let events = try await history.eventsForSessions(device: id, around: dates)
        let sessions = try await history.sessions(
            among: events, device: id, in: dates, filter: filter, gapOverrideMs: gapOverrideMs
        )
        let dated = events.filter { event in
            event.record.time.date.map { dates?.contains($0) ?? true } ?? false
        }
        let undated = events.filter { $0.record.time.date == nil }
        return UsageReport(
            period: period,
            filter: filter,
            summary: UsageSummary(
                dated: dated.map(\.record), undated: undated.map(\.record),
                period: period, filter: filter, now: now, calendar: calendar
            ),
            sessionCount: sessions.count,
            historyStart: try await repository.firstEventDate(device: id)
        )
    }
}
