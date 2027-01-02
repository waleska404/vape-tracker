import SwiftUI

@main
struct VapeTrackerApp: App {
    private let dependencies = Result {
        #if DEBUG
        if let testing = try AppDependencies.uiTesting(arguments: ProcessInfo.processInfo.arguments) { return testing }
        #endif
        return try AppDependencies.live()
    }

    var body: some Scene {
        WindowGroup {
            switch dependencies {
            case .success(let dependencies):
                RootTabView(dependencies: dependencies)
                    .defaultAppStorage(dependencies.settings)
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
