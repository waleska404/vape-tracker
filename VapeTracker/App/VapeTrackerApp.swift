import SwiftUI

@main
struct VapeTrackerApp: App {
    private let dependencies = Result { try AppDependencies.live() }

    var body: some Scene {
        WindowGroup {
            switch dependencies {
            case .success(let dependencies):
                RootTabView()
                    .environment(\.dependencies, dependencies)
            case .failure:
                ContentUnavailableView(
                    "Your data could not be opened",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Nothing has been deleted. Close the app and open it again.")
                )
            }
        }
    }
}
