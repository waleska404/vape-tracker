import SwiftUI

struct EventDetailView: View {
    let event: PuffEvent
    let query: HistoryQuery

    @AppStorage(SessionGapSetting.key) private var gapSetting = SessionGapSetting.accessory
    @State private var context: EventContext?
    @State private var hasFailed = false

    private var record: PuffRecord { event.record }

    var body: some View {
        List {
            Section {
                LabeledContent("Date") {
                    if let date = record.time.date {
                        Text(date, format: .dateTime.day().month().year().hour().minute().second())
                    } else {
                        Text("Unknown")
                    }
                }
                LabeledContent("User") { UserLabel(userMode: record.userMode) }
                LabeledContent("Duration") {
                    Text("\(DurationText.seconds(record.durationMs)) (\(record.durationMs) ms)")
                }
            } footer: {
                Text(qualityExplanation)
            }
            Section {
                if hasFailed {
                    Label("The data could not be saved or read on this iPhone.", systemImage: "exclamationmark.triangle")
                } else if let context {
                    LabeledContent("Since the previous puff") {
                        if let gapMs = context.gapMs {
                            Text(DurationText.long(gapMs))
                        } else {
                            Text("Cannot be known")
                        }
                    }
                    if let session = context.session {
                        NavigationLink {
                            SessionDetailView(session: session)
                        } label: {
                            LabeledContent("Session", value: Self.position(of: event, in: session))
                        }
                    }
                }
            } footer: {
                Text("The time since the previous puff is only known if the accessory stayed on in between.")
            }
            Section("Technical details") {
                LabeledContent("ID", value: String(record.eventID))
                LabeledContent("Power-on", value: String(record.bootID))
                LabeledContent("Time since power-on") {
                    if let uptime = record.startUptimeMs {
                        Text(verbatim: "\(uptime) ms")
                    } else {
                        Text("Unknown")
                    }
                }
                LabeledContent("Source") {
                    switch event.source {
                    case .device: Text("Accessory")
                    case .demo: Text("Demo")
                    case .csv: Text("Imported file")
                    }
                }
                LabeledContent("Saved in the app") {
                    Text(event.importedAt, format: .dateTime.day().month().year().hour().minute())
                }
            }
        }
        .navigationTitle("Puff")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: gapSetting) {
            do {
                context = try await query.context(of: event, gapOverrideMs: gapSetting.overrideMs)
            } catch {
                if !Task.isCancelled { hasFailed = true }
            }
        }
    }

    private var qualityExplanation: LocalizedStringKey {
        switch record.time.quality {
        case .synced: "The accessory's clock was set when this puff was recorded."
        case .backfilled: "Estimated date. The accessory's clock was set later, and the time was worked out from that."
        case .unknown: "The accessory's clock was not set and the date cannot be recovered."
        }
    }

    private static func position(of event: PuffEvent, in session: PuffSession) -> String {
        let index = session.entries.firstIndex { $0.id == event.id } ?? 0
        return String(localized: "\(index + 1) of \(session.entries.count)")
    }
}
