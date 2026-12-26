import Foundation

struct UsageReport: Sendable, Hashable {
    let period: UsagePeriod
    let filter: UserFilter
    let summary: UsageSummary
    /// Date of the oldest dated event in the app. Earlier empty days mean no data, not
    /// necessarily no use.
    let historyStart: Date?
}

/// Reads and summarizes a profile's history, across all its generations.
struct UsageReportQuery: Sendable {
    let repository: any EventRepository
    let now: @Sendable () -> Date
    let calendar: @Sendable () -> Calendar

    func report(device id: UUID, period: UsagePeriod, filter: UserFilter) async throws -> UsageReport {
        let now = now()
        let calendar = calendar()
        let dates = period.dates(now: now, calendar: calendar)
        let dated = try await repository.datedEvents(device: id, in: dates)
        let undated = try await repository.undatedEvents(device: id)
        return UsageReport(
            period: period,
            filter: filter,
            summary: UsageSummary(
                dated: dated.map(\.record), undated: undated.map(\.record),
                period: period, filter: filter, now: now, calendar: calendar
            ),
            historyStart: try await repository.firstEventDate(device: id)
        )
    }
}
