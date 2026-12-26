import SwiftUI

struct SummaryView: View {
    let device: DeviceModel
    let showUndated: (UserFilter) -> Void
    @State private var model: SummaryModel
    /// Counts returns to the foreground, when "today" may have changed.
    @State private var activation = 0
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(SessionGapSetting.key) private var gapSetting = SessionGapSetting.accessory

    init(device: DeviceModel, dependencies: AppDependencies, showUndated: @escaping (UserFilter) -> Void) {
        self.device = device
        self.showUndated = showUndated
        _model = State(initialValue: SummaryModel(dependencies: dependencies))
    }

    private var request: SummaryModel.Request {
        SummaryModel.Request(
            deviceID: device.profile?.id, revision: device.revision,
            period: model.period, filter: model.filter,
            gapOverrideMs: gapSetting.overrideMs, activation: activation
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if let profile = device.profile {
                    content(for: profile)
                } else if device.isLoaded {
                    NoAccessoryView(model: device)
                }
            }
            .navigationTitle("Summary")
        }
        .task(id: request) { await model.load(request) }
        .onChange(of: scenePhase) {
            if scenePhase == .active { activation += 1 }
        }
    }

    private func content(for profile: DeviceProfile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SyncStatusLine(device: device, profile: profile)
                SummaryFilters(model: model)
                if model.hasFailed {
                    Label("The data could not be saved or read on this iPhone.", systemImage: "exclamationmark.triangle")
                } else if let report = model.report {
                    if device.storedEventCount == 0 {
                        ContentUnavailableView(
                            "No events yet", systemImage: "chart.bar",
                            description: Text("Sync to download what the accessory has recorded.")
                        )
                    } else {
                        Group {
                            MetricsSection(metrics: report.summary.metrics, sessionCount: report.sessionCount)
                            UsageChart(summary: report.summary, filter: report.filter)
                                .card()
                            CoverageSection(
                                report: report, coverage: device.generation?.coverage, showUndated: showUndated
                            )
                                .card()
                        }
                        .opacity(model.isLoading ? 0.5 : 1)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .refreshable { await device.syncAndWait() }
        .toolbar {
            Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { device.sync() }
                .disabled(device.isSyncing)
        }
    }
}

private struct SyncStatusLine: View {
    let device: DeviceModel
    let profile: DeviceProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DemoLabel(profile: profile)
            switch device.status {
            case .syncing(let phase):
                Text(phase.message)
            case .failed(let failure):
                Label(failure.message, systemImage: "exclamationmark.triangle")
            case .idle, .finished, .configured:
                if let date = profile.lastSuccessfulSyncAt {
                    Text("Last sync: \(date, format: .dateTime.day().month().hour().minute())")
                } else {
                    Text("Not synced yet")
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

private struct SummaryFilters: View {
    @Bindable var model: SummaryModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Segments truncate their text at the largest sizes; menus do not.
        if dynamicTypeSize.isAccessibilitySize {
            pickers.pickerStyle(.menu)
        } else {
            pickers.pickerStyle(.segmented)
        }
    }

    private var pickers: some View {
        VStack(alignment: .leading, spacing: 8) {
            PeriodPicker(period: $model.period)
            UserPicker(filter: $model.filter)
        }
    }
}

private struct MetricsSection: View {
    let metrics: UsageMetrics
    let sessionCount: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading) {
                Text(metrics.count, format: .number)
                    .font(.system(.largeTitle, weight: .semibold))
                    .monospacedDigit()
                Text("Puffs detected")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .card()

            tiles {
                tile("Active time", value: metrics.count > 0 ? DurationText.long(metrics.totalDurationMs) : "—")
                tile("Average duration", value: metrics.meanDurationMs.map(DurationText.seconds) ?? "—")
            }
            tiles {
                tile("Sessions", value: sessionCount.formatted())
            }
        }
    }

    private func tiles(@ViewBuilder content: () -> some View) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 16))
        return layout { content() }
    }

    private func tile(_ title: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading) {
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .card()
    }
}

/// What the numbers above do and do not include.
private struct CoverageSection: View {
    let report: UsageReport
    let coverage: CoverageState?
    let showUndated: (UserFilter) -> Void
    @Environment(\.calendar) private var calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("About this data")
                .font(.headline)
                .foregroundStyle(Color.primary)
                .accessibilityAddTraits(.isHeader)
            Text("With date: \(report.summary.datedCount) · Without date: \(report.summary.undatedCount)")
            if report.summary.undatedCount > 0 {
                Text(report.period == .all
                    ? "Events without a date count in the totals but are not in the chart."
                    : "Events without a date only count under All.")
                Button("Show events without a date: \(report.summary.undatedCount)") { showUndated(report.filter) }
            }
            if report.summary.estimatedCount > 0 {
                Text("Estimated time: \(report.summary.estimatedCount). It was worked out after syncing the accessory's clock.")
            }
            if let start = report.historyStart, let firstBin = report.summary.bins.first,
               calendar.startOfDay(for: start) > firstBin.dates.lowerBound {
                Text("There is no dated data before \(start, format: .dateTime.day().month().year()). Earlier days are not necessarily days without use.")
            }
            switch coverage {
            case .possibleGap:
                Label("Some events may have been lost before they could be read.", systemImage: "exclamationmark.triangle")
            case .identityConflict:
                Label("This does not look like the same accessory. Syncing stopped to protect your history.", systemImage: "exclamationmark.triangle")
            case .observed, .unknown, nil:
                EmptyView()
            }
            Text("The accessory detects when the vape lights up. It does not measure inhalation or nicotine.")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}
