import SwiftUI

/// Filters and navigation of the history, which other tabs can set.
struct HistoryViewState {
    var period = UsagePeriod.last30Days
    var filter = UserFilter.both
    /// Only events with this kind of date, or nil for all of them.
    var quality: TimeQuality?
    var path = NavigationPath()
}

struct HistoryView: View {
    let device: DeviceModel
    let query: HistoryQuery

    @Binding var state: HistoryViewState
    /// Counts returns to the foreground, when "today" may have changed.
    @State private var activation = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var history: EventHistory?
    /// What `history` answers.
    @State private var loadedRequest: Request?
    @State private var hasFailed = false
    @State private var isExporting = false

    private struct Request: Hashable {
        var deviceID: UUID?
        var revision: Int
        var period: UsagePeriod
        var filter: UserFilter
        var quality: TimeQuality?
        var activation: Int

        /// Asks for the same events, though they may have changed since.
        func hasSameFilters(as other: Request) -> Bool {
            deviceID == other.deviceID && period == other.period && filter == other.filter && quality == other.quality
        }
    }

    private var request: Request {
        Request(
            deviceID: device.profile?.id, revision: device.revision,
            period: state.period, filter: state.filter, quality: state.quality, activation: activation
        )
    }

    var body: some View {
        NavigationStack(path: $state.path) {
            Group {
                if let profile = device.profile {
                    list(for: profile)
                } else if device.isLoaded {
                    NoAccessoryView(model: device)
                }
            }
            .navigationTitle("History")
            .navigationDestination(for: PuffEvent.self) { EventDetailView(event: $0, query: query) }
        }
        .task(id: request) { await load() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { activation += 1 }
        }
    }

    private func load() async {
        let request = request
        guard let deviceID = request.deviceID else { return }
        // Also runs when coming back from a puff: keep every page already shown.
        let isRefresh = loadedRequest?.hasSameFilters(as: request) ?? false
        do {
            let result = try await query.firstPage(
                device: deviceID, period: request.period, filter: request.filter, quality: request.quality,
                through: isRefresh ? history?.readThrough : nil
            )
            guard !Task.isCancelled else { return }
            history = result
            loadedRequest = request
            hasFailed = false
        } catch {
            if !Task.isCancelled { hasFailed = true }
        }
    }

    private func loadNextPage(before date: Date) async {
        guard let request = loadedRequest, let deviceID = request.deviceID else { return }
        do {
            let page = try await query.nextPage(
                device: deviceID, period: request.period, filter: request.filter, quality: request.quality, before: date
            )
            // The list may have been reloaded meanwhile.
            guard !Task.isCancelled, loadedRequest == request, history?.next == date else { return }
            history?.append(page)
        } catch {
            if !Task.isCancelled { hasFailed = true }
        }
    }

    private func list(for profile: DeviceProfile) -> some View {
        List {
            Section {
                PeriodPicker(period: $state.period)
                    .disabled(state.quality == .unknown)
                UserPicker(filter: $state.filter)
                DateQualityPicker(quality: $state.quality)
            } header: {
                DemoLabel(profile: profile)
                    .textCase(nil)
            } footer: {
                if let history, history.hiddenUndatedCount > 0 {
                    Button("Show events without a date: \(history.hiddenUndatedCount)") { state.quality = .unknown }
                        .font(.footnote)
                }
            }
            if hasFailed {
                Label("The data could not be saved or read on this iPhone.", systemImage: "exclamationmark.triangle")
            } else if let history {
                if history.days.isEmpty, history.undated.isEmpty, history.next == nil {
                    Text("No events match these filters.")
                        .foregroundStyle(.secondary)
                }
                ForEach(history.days) { day in
                    Section {
                        rows(day.events)
                    } header: {
                        Text(day.start, format: .dateTime.weekday(.wide).day().month(.wide).year())
                    }
                }
                if let next = history.next {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .id(next)
                        .task { await loadNextPage(before: next) }
                } else if !history.undated.isEmpty {
                    Section("No date") { rows(history.undated) }
                }
            }
        }
        .pickerStyle(.menu)
        .refreshable { await device.syncAndWait() }
        .toolbar {
            Button("Export data", systemImage: "square.and.arrow.up") { isExporting = true }
        }
        .sheet(isPresented: $isExporting) {
            ExportView(
                profile: profile, service: device.exportService,
                selection: .init(period: state.period, filter: state.filter, quality: state.quality)
            )
        }
    }

    private func rows(_ events: [PuffEvent]) -> some View {
        ForEach(events) { event in
            NavigationLink(value: event) { EventRow(event: event) }
        }
    }
}

struct EventRow: View {
    let event: PuffEvent

    var body: some View {
        // Falls back to two lines when the text is large.
        ViewThatFits(in: .horizontal) {
            HStack {
                description
                Spacer()
                duration
            }
            VStack(alignment: .leading) {
                description
                duration
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let date = event.record.time.date {
                HStack {
                    Text(date, format: .dateTime.hour().minute().second())
                        .monospacedDigit()
                    if event.record.time.quality == .backfilled {
                        Text("Estimated")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No date · power-on \(event.record.bootID)")
            }
            UserLabel(userMode: event.record.userMode)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var duration: some View {
        Text(DurationText.seconds(event.record.durationMs))
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}
