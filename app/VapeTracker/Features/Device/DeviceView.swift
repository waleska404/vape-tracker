import SwiftUI

struct DeviceView: View {
    let model: DeviceModel
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isStartingNewHistory = false

    var body: some View {
        NavigationStack {
            Group {
                if let profile = model.profile {
                    details(of: profile)
                } else if model.isLoaded {
                    NoAccessoryView(model: model)
                }
            }
            .navigationTitle("Device")
            .toolbar {
                if model.profile == nil, !model.archivedProfiles.isEmpty {
                    NavigationLink("Archived") { ArchivedAccessoriesView(model: model) }
                }
            }
        }
    }

    private func details(of profile: DeviceProfile) -> some View {
        List {
            Section {
                Button {
                    newName = profile.displayName
                    isRenaming = true
                } label: {
                    LabeledContent("Name") {
                        HStack {
                            Text(profile.displayName)
                            Image(systemName: "pencil").accessibilityHidden(true)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityHint("Changes the name")
                LabeledContent("Events saved in the app", value: model.storedEventCount, format: .number)
                LabeledContent("Last sync") {
                    if let date = profile.lastSuccessfulSyncAt {
                        Text(date, format: .dateTime.day().month().hour().minute())
                    } else {
                        Text("Never")
                    }
                }
            } footer: {
                if profile.source == .demo {
                    Text("Demo: this accessory is simulated and its data is invented.")
                }
            }
            Section {
                if model.isSyncing {
                    Button("Cancel", role: .cancel) { model.cancel() }
                } else {
                    Button("Sync now") { model.sync() }
                    Button("Read the whole history again") { model.sync(rereadsHistory: true) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    SyncStatusText(status: model.status)
                    if model.generation?.coverage == .possibleGap {
                        Text("Some events may have been lost before they could be read.")
                    }
                    Text("Reading everything again can recover dates. It deletes nothing and creates no duplicates.")
                }
            }
            if model.canStartNewHistory {
                newHistory
            }
            Section {
                NavigationLink {
                    SessionGapView(model: model)
                } label: {
                    LabeledContent("Time between sessions") {
                        if let configuration = model.snapshots.configuration?.configuration {
                            Text(DurationText.long(configuration.sessionGapMs))
                        }
                    }
                }
                NavigationLink("Technical details") { DeviceDetailsView(model: model) }
                NavigationLink("Privacy and data") { PrivacyView(model: model) }
                if !model.archivedProfiles.isEmpty {
                    NavigationLink("Archived accessories") { ArchivedAccessoriesView(model: model) }
                }
            }
        }
        .alert("Name", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Save") { Task { await model.rename(to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var newHistory: some View {
        Section {
            Button("Start a new history") { isStartingNewHistory = true }
                .confirmationDialog("Start a new history?", isPresented: $isStartingNewHistory, titleVisibility: .visible) {
                    Button("Start a new history") { Task { await model.startNewHistory() } }
                } message: {
                    Text("The app keeps everything saved so far and downloads the accessory's records separately. Puffs present in both would be counted twice.")
                }
        } footer: {
            Text("Do this only if it is your accessory and its memory was erased or replaced. If it is a different one, disconnect it.")
        }
    }
}

struct SyncStatusText: View {
    let status: DeviceModel.Status

    var body: some View {
        switch status {
        case .idle:
            EmptyView()
        case .syncing(let phase):
            Text(phase.message)
        case .configured(let configuration):
            Text("Saved in the accessory: \(DurationText.long(configuration.sessionGapMs))")
        case .finished(let report):
            if report.hasMore {
                Text("There are more events to download. Sync again to continue.")
            } else {
                Text("Up to date. New events: \(report.insertedCount)")
            }
            if report.isClockUnsynced {
                Text("The accessory's clock could not be set. New events will have no date for now.")
            }
        case .failed(let failure):
            Label(failure.message, systemImage: "exclamationmark.triangle")
        }
    }
}

extension SyncPhase {
    var message: LocalizedStringKey {
        switch self {
        case .connecting, .identifying: "Connecting…"
        case .checkingClock, .synchronizingClock: "Checking the clock…"
        case .downloading(let received, let expected?): "Downloading: \(received) of \(expected)"
        case .downloading(let received, nil): "Downloading: \(received)"
        case .finishing: "Finishing…"
        case .waitingBusy: "The accessory is recording. Waiting…"
        case .waitingToReconnect: "Connection lost. Trying again…"
        }
    }
}

extension SyncFailure {
    var message: LocalizedStringKey {
        switch self {
        case .connectionLost: "The accessory could not be reached. Saved data is not affected."
        case .unreliableData: "The accessory sent data that could not be read. Try again."
        case .deviceBusy: "The accessory is busy. Try again in a moment."
        case .unsupportedProtocol, .unsupportedCommand: "This app version does not support the accessory's firmware."
        case .identityConflict: "This does not look like the same accessory. Syncing stopped to protect your history."
        case .storage: "The data could not be saved or read on this iPhone."
        case .device: "The accessory reported an error."
        case .alreadyRunning, .cancelled: "Sync did not finish."
        }
    }
}
