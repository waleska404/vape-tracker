import SwiftUI

/// Tab content for a feature that has not been built yet.
struct PendingFeatureView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let message: LocalizedStringKey

    var body: some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
                .navigationTitle(title)
        }
        .tabItem { Label(title, systemImage: systemImage) }
    }
}
