import SwiftUI

/// Base navigation.
struct RootTabView: View {
    private let dependencies: AppDependencies
    @State private var device: DeviceModel

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        _device = State(initialValue: DeviceModel(dependencies: dependencies))
    }

    private var historyQuery: HistoryQuery {
        HistoryQuery(repository: dependencies.repository, now: dependencies.now, calendar: dependencies.calendar)
    }

    var body: some View {
        TabView {
            SummaryView(device: device, dependencies: dependencies)
                .tabItem { Label("Summary", systemImage: "chart.bar") }
            HistoryView(device: device, query: historyQuery)
                .tabItem { Label("History", systemImage: "list.bullet") }
            SessionsView(device: device, query: historyQuery)
                .tabItem { Label("Sessions", systemImage: "clock") }
            DeviceView(model: device)
                .tabItem { Label("Device", systemImage: "sensor") }
        }
        .task { await device.load() }
    }
}
