import SwiftUI

@main
struct VapeTrackerApp: App {
    private let dependencies = AppDependencies.live

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(\.dependencies, dependencies)
        }
    }
}
