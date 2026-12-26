import Foundation
import Observation

@MainActor
@Observable
final class SummaryModel {
    /// Everything a report depends on. The view reloads when it changes.
    struct Request: Hashable {
        var deviceID: UUID?
        var revision: Int
        var period: UsagePeriod
        var filter: UserFilter
        var gapOverrideMs: Int64?
        var activation: Int
    }

    var period = UsagePeriod.today
    var filter = UserFilter.personal
    private(set) var report: UsageReport?
    private(set) var hasFailed = false
    /// The report still answers an earlier request.
    private(set) var isLoading = false

    private let query: UsageReportQuery

    init(dependencies: AppDependencies) {
        query = UsageReportQuery(
            repository: dependencies.repository, now: dependencies.now, calendar: dependencies.calendar
        )
    }

    func load(_ request: Request) async {
        guard let deviceID = request.deviceID else {
            report = nil
            return
        }
        isLoading = true
        do {
            let report = try await query.report(
                device: deviceID, period: request.period, filter: request.filter, gapOverrideMs: request.gapOverrideMs
            )
            // A newer request has replaced this one.
            guard !Task.isCancelled else { return }
            self.report = report
            hasFailed = false
            isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            hasFailed = true
            isLoading = false
        }
    }
}
