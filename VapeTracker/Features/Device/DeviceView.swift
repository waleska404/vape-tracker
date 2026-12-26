import SwiftUI

struct DeviceView: View {
    @State private var model: DeviceModel

    init(dependencies: AppDependencies) {
        _model = State(initialValue: DeviceModel(dependencies: dependencies))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let profile = model.profile {
                    details(of: profile)
                } else if model.isLoaded {
                    welcome
                }
            }
            .navigationTitle("Device")
        }
        .task { await model.load() }
    }

    private var welcome: some View {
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

    private func details(of profile: DeviceProfile) -> some View {
        List {
            Section {
                LabeledContent("Name", value: profile.displayName)
                LabeledContent("Events saved in the app", value: model.storedEventCount, format: .number)
                LabeledContent("Last sync") {
                    if let date = profile.lastSuccessfulSyncAt {
                        Text(date, format: .dateTime.day().month().hour().minute())
                    } else {
                        Text("Never")
                    }
                }
            } footer: {
                Text("Demo: this accessory is simulated and its data is invented.")
            }
            Section {
                if model.isSyncing {
                    Button("Cancel", role: .cancel) { model.cancel() }
                } else {
                    Button("Sync now") { model.sync() }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    status
                    if model.generation?.coverage == .possibleGap {
                        Text("Some events may have been lost before they could be read.")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.status {
        case .idle:
            EmptyView()
        case .syncing(let phase):
            Text(phase.message)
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

private extension SyncPhase {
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

private extension SyncFailure {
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
