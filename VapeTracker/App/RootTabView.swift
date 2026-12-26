import SwiftUI

/// Base navigation. Tabs other than Device are placeholders until their feature is implemented.
struct RootTabView: View {
    @Environment(\.dependencies) private var dependencies

    var body: some View {
        TabView {
            PendingFeatureView(
                title: "Summary",
                systemImage: "chart.bar",
                message: "No data yet. The usage summary will arrive in a future version."
            )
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
            if let dependencies {
                DeviceView(dependencies: dependencies)
                    .tabItem { Label("Device", systemImage: "sensor") }
            }
        }
    }
}

#Preview {
    RootTabView()
}
