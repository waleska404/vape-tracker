import SwiftUI

/// Base navigation.
struct RootTabView: View {
    nonisolated static let hasSeenWelcomeKey = "hasSeenWelcome"

    private let dependencies: AppDependencies
    @State private var device: DeviceModel
    @State private var section = Section.summary
    @State private var historyState = HistoryViewState()
    @AppStorage(Self.hasSeenWelcomeKey) private var hasSeenWelcome = false

    private enum Section { case summary, history, sessions, device }

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        _device = State(initialValue: DeviceModel(dependencies: dependencies))
    }

    private var historyQuery: HistoryQuery {
        HistoryQuery(repository: dependencies.repository, now: dependencies.now, calendar: dependencies.calendar)
    }

    private var needsWelcome: Bool {
        !hasSeenWelcome && device.profile == nil && device.archivedProfiles.isEmpty && device.status != .failed(.storage)
    }

    var body: some View {
        Group {
            if !device.isLoaded {
                ProgressView()
            } else if needsWelcome {
                WelcomeView(model: device) { hasSeenWelcome = true }
            } else {
                tabs.onAppear { hasSeenWelcome = true }
            }
        }
        .task {
            // Exported files are only needed while they are being shared.
            try? device.exportService.removeFiles()
            await device.load()
        }
    }

    private var tabs: some View {
        TabView(selection: $section) {
            Tab("Summary", systemImage: "chart.bar", value: Section.summary) {
                SummaryView(device: device, dependencies: dependencies, showUndated: showUndated)
            }
            Tab("History", systemImage: "list.bullet", value: Section.history) {
                HistoryView(device: device, query: historyQuery, state: $historyState)
            }
            Tab("Sessions", systemImage: "clock", value: Section.sessions) {
                SessionsView(device: device, query: historyQuery)
            }
            Tab("Device", systemImage: "sensor", value: Section.device) {
                DeviceView(model: device)
            }
        }
    }

    /// Lists the events without a date that the summary counts.
    private func showUndated(for filter: UserFilter) {
        historyState = HistoryViewState(filter: filter, quality: .unknown)
        section = .history
    }
}
