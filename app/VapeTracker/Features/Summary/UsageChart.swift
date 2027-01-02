import Charts
import SwiftUI

/// Puffs over time. Touching a bar shows its exact values, which are also available as a list.
struct UsageChart: View {
    let summary: UsageSummary
    let filter: UserFilter

    @State private var touchedDate: Date?
    /// Stays after lifting the finger, so the value can be read.
    @State private var selectedID: Date?

    private var selectedBin: UsageBin? { summary.bins.first { $0.id == selectedID } }
    private var highestCount: Int { summary.bins.map(\.count).max() ?? 0 }
    private var series: [UserMode] {
        UserMode.allCases.filter(filter.includes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                if highestCount > 0 { selectionLine }
            }
            if highestCount > 0 {
                chart
                valuesList
            } else {
                Text(summary.undatedCount > 0 && summary.bins.isEmpty
                    ? "None of these events has a date." : "No puffs detected in this period.")
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: touchedDate) {
            guard let touchedDate else { return }
            selectedID = summary.bins.first { $0.dates.contains(touchedDate) }?.id
        }
        .onChange(of: summary) { selectedID = nil }
    }

    private var title: LocalizedStringKey {
        switch summary.binUnit {
        case .hour: "Puffs by hour"
        case .day: "Puffs by day"
        case .week: "Puffs by week"
        case .month: "Puffs by month"
        }
    }

    private var selectionLine: some View {
        Group {
            if let selectedBin {
                Text("\(label(for: selectedBin)): \(values(of: selectedBin))")
            } else {
                Text("Touch a bar to see its value")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private var chart: some View {
        Chart(summary.bins) { bin in
            ForEach(series, id: \.self) { userMode in
                BarMark(
                    x: .value("Date", bin.dates.lowerBound, unit: summary.binUnit.component),
                    y: .value("Puffs", bin.count(of: userMode)),
                    width: .ratio(0.7)
                )
                .foregroundStyle(by: .value("User", userMode.name))
                .opacity(selectedID == nil || selectedID == bin.id ? 1 : 0.4)
                .accessibilityLabel(Text(label(for: bin)))
                .accessibilityValue(Text("\(userMode.name): \(bin.count(of: userMode))"))
                .accessibilityHidden(bin.count(of: userMode) == 0)
            }
        }
        .chartForegroundStyleScale(domain: series.map(\.name), range: series.map(\.color))
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartXSelection(value: $touchedDate)
        // At least 4, so that the axis never needs fractions of a puff.
        .chartYScale(domain: 0...max(4, highestCount))
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
        .chartXAxis { xAxis }
        .frame(height: 200)
    }

    @AxisContentBuilder
    private var xAxis: some AxisContent {
        switch summary.binUnit {
        case .hour:
            AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            }
        case .day where summary.bins.count <= 7:
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
            }
        case .day, .week:
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        case .month:
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits))
            }
        }
    }

    private var valuesList: some View {
        DisclosureGroup("Exact values") {
            VStack(spacing: 8) {
                ForEach(summary.bins.filter { $0.count > 0 }) { bin in
                    LabeledContent(label(for: bin), value: values(of: bin))
                }
            }
            .padding(.top, 8)
        }
        .font(.subheadline)
    }

    private func label(for bin: UsageBin) -> String {
        let start = bin.dates.lowerBound
        // The end is exclusive; show the last day it includes.
        let lastDay = start..<max(start, bin.dates.upperBound.addingTimeInterval(-1))
        return switch summary.binUnit {
        case .hour: (bin.dates).formatted(.interval.hour().minute())
        case .day: start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        case .week: lastDay.formatted(.interval.day().month(.abbreviated))
        case .month: start.formatted(.dateTime.month(.wide).year())
        }
    }

    private func values(of bin: UsageBin) -> String {
        guard series.count > 1 else { return bin.count(of: series[0]).formatted() }
        return series.map { "\($0.name) \(bin.count(of: $0).formatted())" }.joined(separator: " · ")
    }
}

private extension UsageBin {
    func count(of userMode: UserMode) -> Int {
        switch userMode {
        case .personal: personalCount
        case .guest: guestCount
        }
    }
}

extension UserMode {
    var name: String {
        switch self {
        case .personal: String(localized: "Personal")
        case .guest: String(localized: "Guests")
        }
    }

    var color: Color {
        switch self {
        case .personal: Color(.personalUse)
        case .guest: Color(.guestUse)
        }
    }
}
