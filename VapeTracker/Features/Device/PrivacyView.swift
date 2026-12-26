import SwiftUI

struct PrivacyView: View {
    let model: DeviceModel
    @State private var isExporting = false
    @State private var isArchiving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        List {
            Section {
                Text("Your history is stored only on this iPhone. The app has no account, ads or analytics and does not use the Internet.")
                Text("It is protected by the iPhone's own encryption and is included in its backups. The app adds no further encryption.")
            }
            if let profile = model.profile {
                Section {
                    Button("Export data") { isExporting = true }
                }
                Section {
                    Button("Archive accessory") { isArchiving = true }
                        .confirmationDialog("Archive this accessory?", isPresented: $isArchiving, titleVisibility: .visible) {
                            Button("Archive") { Task { await model.archive() } }
                        } message: {
                            Text("Its data is kept but no longer shown. You can restore it from the Device tab.")
                        }
                    DeleteDataButton(model: model, profile: profile)
                } footer: {
                    if model.status == .failed(.storage) { SyncStatusText(status: model.status) }
                }
            }
            Section {
                LabeledContent("Time zone", value: timeZone.identifier)
                Button("Change language in Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } footer: {
                Text("Days and hours follow the iPhone's time zone.")
            }
        }
        .navigationTitle("Privacy and data")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.profile?.id) { dismiss() }
        .sheet(isPresented: $isExporting) {
            if let profile = model.profile { ExportView(profile: profile, service: model.exportService) }
        }
    }
}

/// Deletes a profile's data after confirmation.
struct DeleteDataButton: View {
    let model: DeviceModel
    let profile: DeviceProfile
    @State private var isConfirming = false

    var body: some View {
        Button("Delete data", role: .destructive) { isConfirming = true }
            .confirmationDialog(
                "Delete the data of “\(profile.displayName)”?", isPresented: $isConfirming, titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { Task { await model.delete(profile) } }
            } message: {
                if profile.source == .demo {
                    Text("The demo's events and settings will be deleted from this iPhone. This cannot be undone, but you can start a new demo.")
                } else {
                    Text("All its events will be deleted from this iPhone. This cannot be undone. The accessory is not erased: if you connect it again, the app will download what it still keeps.")
                }
            }
    }
}

struct ArchivedAccessoriesView: View {
    let model: DeviceModel

    var body: some View {
        List {
            ForEach(model.archivedProfiles) { profile in
                Section {
                    Button("Restore") { Task { await model.restore(profile) } }
                    DeleteDataButton(model: model, profile: profile)
                } header: {
                    Text(profile.displayName).textCase(nil)
                } footer: {
                    if let date = profile.archivedAt {
                        Text("Archived on \(date, format: .dateTime.day().month().year())")
                    }
                }
            }
            if model.archivedProfiles.isEmpty {
                Text("No archived accessories.")
            } else if model.profile != nil {
                Text("Restoring one archives the current accessory.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Archived accessories")
        .navigationBarTitleDisplayMode(.inline)
    }
}
