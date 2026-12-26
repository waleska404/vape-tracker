import SwiftUI

/// What the accessory reported the last time. None of it is live.
struct DeviceDetailsView: View {
    let model: DeviceModel

    var body: some View {
        List {
            if let info = model.profile?.lastObservedInfo {
                Section {
                    LabeledContent("Firmware", value: info.firmwareVersion)
                    LabeledContent("Protocol", value: String(info.protocolVersion))
                    LabeledContent("Board", value: info.board)
                    LabeledContent("Power-on", value: String(info.bootID))
                    LabeledContent("Clock when connecting") {
                        if info.isClockSynced { Text("On time") } else { Text("Not set") }
                    }
                } footer: {
                    if let date = model.profile?.lastConnectedAt {
                        Text("As of \(date, format: .dateTime.day().month().hour().minute()). The app sets the clock when needed.")
                    }
                }
                Section("Stored in the accessory") {
                    LabeledContent("Events", value: info.retainedEventCount, format: .number)
                    if let oldest = info.bounds.oldestEventID, let newest = info.bounds.newestEventID {
                        LabeledContent("Range of IDs") { Text(verbatim: "\(oldest)–\(newest)") }
                    }
                    LabeledContent("Capacity", value: info.recordSlots, format: .number)
                }
            } else {
                Text("Sync to see the accessory's details.")
            }
            if let snapshot = model.snapshots.stats {
                Section {
                    LabeledContent("Current mode") { UserLabel(userMode: snapshot.stats.currentMode) }
                    totals("Personal", count: snapshot.stats.personalCount, durationMs: snapshot.stats.personalDurationMs)
                    totals("Guests", count: snapshot.stats.guestCount, durationMs: snapshot.stats.guestDurationMs)
                } header: {
                    Text("Accessory totals")
                } footer: {
                    Text("As of \(snapshot.retrievedAt, format: .dateTime.day().month().hour().minute()). The accessory counts since its last reset, so these can differ from the app's history. The mode is changed with the accessory's button.")
                }
            }
        }
        .navigationTitle("Technical details")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func totals(_ title: LocalizedStringKey, count: Int64, durationMs: Int64) -> some View {
        LabeledContent(title) { Text(verbatim: "\(count.formatted()) · \(DurationText.long(durationMs))") }
    }
}
