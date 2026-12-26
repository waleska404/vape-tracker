import SwiftUI

struct SessionsView: View {
    let device: DeviceModel
    let query: HistoryQuery

    @AppStorage(SessionGapSetting.key) private var gapSetting = SessionGapSetting.accessory
    @State private var period = UsagePeriod.last30Days
    @State private var filter = UserFilter.both
    /// Counts returns to the foreground, when "today" may have changed.
    @State private var activation = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var history: SessionHistory?
    @State private var hasFailed = false

    private struct Request: Hashable {
        var deviceID: UUID?
        var revision: Int
        var period: UsagePeriod
        var filter: UserFilter
        var gapOverrideMs: Int64?
        var activation: Int
    }

    private var request: Request {
        Request(
            deviceID: device.profile?.id, revision: device.revision,
            period: period, filter: filter, gapOverrideMs: gapSetting.overrideMs, activation: activation
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if let profile = device.profile {
                    list(for: profile)
                } else if device.isLoaded {
                    NoAccessoryView(model: device)
                }
            }
            .navigationTitle("Sessions")
            .navigationDestination(for: PuffSession.self) { SessionDetailView(session: $0) }
        }
        .task(id: request) { await load() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { activation += 1 }
        }
    }

    private func load() async {
        guard let deviceID = request.deviceID else { return }
        do {
            let result = try await query.sessions(
                device: deviceID, period: period, filter: filter, gapOverrideMs: gapSetting.overrideMs
            )
            guard !Task.isCancelled else { return }
            history = result
            hasFailed = false
        } catch {
            if !Task.isCancelled { hasFailed = true }
        }
    }

    private func list(for profile: DeviceProfile) -> some View {
        List {
            Section {
                PeriodPicker(period: $period)
                UserPicker(filter: $filter)
                Picker("New session after", selection: $gapSetting) {
                    ForEach(SessionGapSetting.allCases, id: \.self) { setting in
                        if let overrideMs = setting.overrideMs {
                            Text(DurationText.long(overrideMs)).tag(setting)
                        } else {
                            Text("Accessory").tag(setting)
                        }
                    }
                }
            } header: {
                DemoLabel(profile: profile)
                    .textCase(nil)
            } footer: {
                if let history {
                    Text("A new session starts after \(DurationText.long(history.gapMs)) without puffs, when the user changes or when the accessory restarts. Changing this only affects how the app groups puffs.")
                }
            }
            if hasFailed {
                Label("The data could not be saved or read on this iPhone.", systemImage: "exclamationmark.triangle")
            } else if let history {
                if history.count == 0 {
                    Text("No sessions match these filters.")
                        .foregroundStyle(.secondary)
                }
                ForEach(history.days) { day in
                    Section {
                        rows(day.sessions)
                    } header: {
                        Text(day.start, format: .dateTime.weekday(.wide).day().month(.wide).year())
                    }
                }
                if !history.undated.isEmpty {
                    Section("No date") { rows(history.undated) }
                }
            }
        }
        .pickerStyle(.menu)
        .refreshable { await device.syncAndWait() }
    }

    private func rows(_ sessions: [PuffSession]) -> some View {
        ForEach(sessions) { session in
            NavigationLink(value: session) { SessionRow(session: session) }
        }
    }
}

private struct SessionRow: View {
    let session: PuffSession

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SessionTitle(session: session)
                .font(.headline)
            UserLabel(userMode: session.userMode)
            Text("Puffs: \(session.entries.count) · Active: \(DurationText.seconds(session.activeMs)) · Length: \(DurationText.long(session.durationMs))")
                .foregroundStyle(.secondary)
            if session.isPossiblyPartial {
                Text("Possibly incomplete")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

struct SessionTitle: View {
    let session: PuffSession

    var body: some View {
        if let date = session.start.date {
            if session.start.quality == .backfilled {
                Text("\(date, format: .dateTime.hour().minute()) (estimated)")
            } else {
                Text(date, format: .dateTime.hour().minute())
            }
        } else {
            Text("No date · power-on \(session.entries[0].event.record.bootID)")
        }
    }
}
