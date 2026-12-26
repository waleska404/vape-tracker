import SwiftUI

/// Base navigation.
struct RootTabView: View {
    private let dependencies: AppDependencies
    @State private var device: DeviceModel
    @State private var tab = Tab.summary
    @State private var historyState = HistoryViewState()

    private enum Tab { case summary, history, sessions, device }

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        _device = State(initialValue: DeviceModel(dependencies: dependencies))
    }

    private var historyQuery: HistoryQuery {
        HistoryQuery(repository: dependencies.repository, now: dependencies.now, calendar: dependencies.calendar)
    }

    var body: some View {
        TabView(selection: $tab) {
            SummaryView(device: device, dependencies: dependencies, showUndated: showUndated)
                .tabItem { Label("Summary", systemImage: "chart.bar") }
                .tag(Tab.summary)
            HistoryView(device: device, query: historyQuery, state: $historyState)
                .tabItem { Label("History", systemImage: "list.bullet") }
                .tag(Tab.history)
            SessionsView(device: device, query: historyQuery)
                .tabItem { Label("Sessions", systemImage: "clock") }
                .tag(Tab.sessions)
            DeviceView(model: device)
                .tabItem { Label("Device", systemImage: "sensor") }
                .tag(Tab.device)
        }
        .task { await device.load() }
    }

    /// Lists the events without a date that the summary counts.
    private func showUndated(for filter: UserFilter) {
        historyState = HistoryViewState(filter: filter, quality: .unknown)
        tab = .history
    }
}
