import SwiftUI

/// Base navigation. History and Sessions are placeholders until they are implemented.
struct RootTabView: View {
    private let dependencies: AppDependencies
    @State private var device: DeviceModel

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        _device = State(initialValue: DeviceModel(dependencies: dependencies))
    }

    var body: some View {
        TabView {
            SummaryView(device: device, dependencies: dependencies)
                .tabItem { Label("Summary", systemImage: "chart.bar") }
            PendingFeatureView(
                title: "History",
                systemImage: "list.bullet",
                message: "Activations recorded by the accessory will appear here."
            )
            PendingFeatureView(
                title: "Sessions",
                systemImage: "clock",
                message: "Activations close together in time will be grouped here."
            )
            DeviceView(model: device)
                .tabItem { Label("Device", systemImage: "sensor") }
        }
        .task { await device.load() }
    }
}
