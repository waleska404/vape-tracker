import SwiftUI

/// Base navigation. Each tab is a placeholder until its feature is implemented.
struct RootTabView: View {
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
            PendingFeatureView(
                title: "Device",
                systemImage: "sensor",
                message: "Connecting to the accessory is not available yet."
            )
        }
    }
}

#Preview {
    RootTabView()
}
