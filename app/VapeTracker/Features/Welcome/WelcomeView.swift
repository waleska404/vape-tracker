import SwiftUI

/// First screen of a new installation. Asks for no permission.
struct WelcomeView: View {
    let model: DeviceModel
    let skip: () -> Void
    /// Grows with the text, so that every paragraph starts at the same place.
    @ScaledMetric(relativeTo: .title2) private var iconWidth = 32

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Record and understand your use")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                point(
                    "The accessory detects when your vape lights up and for how long. It does not measure inhalation or nicotine.",
                    systemImage: "sensor"
                )
                point("It works without your iPhone. The app downloads what it recorded.", systemImage: "arrow.down.circle")
                point("Your data stays on this iPhone. There is no account and nothing is sent anywhere.", systemImage: "lock")
                Text("The demo uses a simulated accessory and invented data. Connecting to a real accessory is not available yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .padding(.top, 24)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button { Task { await model.startDemo() } } label: {
                    Text("Try the demo").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Not now", action: skip)
            }
            .controlSize(.large)
            .padding()
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func point(_ text: LocalizedStringKey, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            Text(text)
        }
    }
}
