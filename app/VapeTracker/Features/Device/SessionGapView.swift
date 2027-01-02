import SwiftUI

/// Changes the session gap stored in the accessory. The value shown as current is always
/// one the accessory confirmed.
struct SessionGapView: View {
    let model: DeviceModel
    @AppStorage(SessionGapSetting.key) private var appSetting = SessionGapSetting.accessory
    @State private var minutes = 5
    @State private var seconds = 0

    private var snapshot: ConfigurationSnapshot? { model.snapshots.configuration }
    private var chosenMs: Int64 { Int64(minutes * 60 + seconds) * 1000 }
    private var allowed: ClosedRange<Int64> {
        snapshot?.configuration.allowedSessionGapMs ?? DeviceCommand.sessionGapRange
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Current value") {
                    if let snapshot {
                        Text(DurationText.long(snapshot.configuration.sessionGapMs))
                    } else {
                        Text("Unknown")
                    }
                }
            } footer: {
                if let snapshot {
                    Text("Confirmed by the accessory on \(snapshot.retrievedAt, format: .dateTime.day().month().hour().minute()).")
                }
            }
            Section {
                Picker("Minutes", selection: $minutes) {
                    ForEach(0...60, id: \.self) { Text($0, format: .number).tag($0) }
                }
                Picker("Seconds", selection: $seconds) {
                    ForEach(0...59, id: \.self) { Text($0, format: .number).tag($0) }
                }
                Button("Save in the accessory") { model.setSessionGap(milliseconds: chosenMs) }
                    .disabled(model.isSyncing || !allowed.contains(chosenMs) || chosenMs == snapshot?.configuration.sessionGapMs)
            } header: {
                Text("New value")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("From \(DurationText.long(allowed.lowerBound)) to \(DurationText.long(allowed.upperBound)). A pause this long starts a new session.")
                    SyncStatusText(status: model.status)
                    if appSetting != .accessory {
                        Text("The Sessions tab is using its own value, so this change will not be seen there.")
                    }
                }
            }
        }
        .navigationTitle("Time between sessions")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: snapshot?.configuration.sessionGapMs, initial: true) { _, gapMs in
            guard let gapMs else { return }
            minutes = Int(gapMs / 60_000)
            seconds = Int(gapMs % 60_000 / 1000)
        }
    }
}
