import SwiftUI

/// Shown wherever a profile is needed and there is none.
struct NoAccessoryView: View {
    let model: DeviceModel

    var body: some View {
        ContentUnavailableView {
            Label("No accessory", systemImage: "sensor")
        } description: {
            Text("Connecting to a real accessory is not available yet. You can try the app with a simulated one and invented data.")
            if case .failed(let failure) = model.status {
                Text(failure.message)
            }
        } actions: {
            Button("Try the demo") { Task { await model.startDemo() } }
                .buttonStyle(.borderedProminent)
        }
    }
}
