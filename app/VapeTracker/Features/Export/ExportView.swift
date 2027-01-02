import SwiftUI

/// Chooses what to export and shares it as a file. Nothing leaves the app until the user
/// picks a destination in the share sheet.
struct ExportView: View {
    let profile: DeviceProfile
    let service: ExportService

    @State private var selection: Selection
    @State private var export: ExportService.Export?
    @State private var isPreparing = false
    @State private var hasFailed = false
    @Environment(\.dismiss) private var dismiss

    struct Selection: Hashable {
        var period = UsagePeriod.all
        var filter = UserFilter.both
        var quality: TimeQuality?
    }

    init(profile: DeviceProfile, service: ExportService, selection: Selection = Selection()) {
        self.profile = profile
        self.service = service
        _selection = State(initialValue: selection)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PeriodPicker(period: $selection.period)
                        .disabled(selection.quality == .unknown)
                    UserPicker(filter: $selection.filter)
                    DateQualityPicker(quality: $selection.quality)
                } footer: {
                    if selection.period != .all, selection.quality != .unknown {
                        Text("Events without a date are only included when the period is All.")
                    }
                }
                Section {
                    if let export {
                        LabeledContent("Events", value: export.eventCount, format: .number)
                        ShareLink("Share file", item: export.url)
                    } else {
                        Button("Prepare file") { Task { await prepare() } }
                            .disabled(isPreparing)
                    }
                    if hasFailed {
                        Label("The file could not be created.", systemImage: "exclamationmark.triangle")
                    }
                } footer: {
                    Text("The CSV file shows when and how the vape was used. Share it only with people you trust.")
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .onChange(of: selection) {
            export = nil
            hasFailed = false
        }
    }

    private func prepare() async {
        let requested = selection
        isPreparing = true
        defer { isPreparing = false }
        do {
            let result = try await service.export(
                profile, period: requested.period, filter: requested.filter, quality: requested.quality
            )
            if requested == selection { export = result }
        } catch {
            hasFailed = true
        }
    }
}
