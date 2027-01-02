import SwiftUI

struct SessionDetailView: View {
    let session: PuffSession

    var body: some View {
        List {
            Section {
                LabeledContent("Start") {
                    if let date = session.start.date {
                        Text(date, format: .dateTime.day().month().year().hour().minute().second())
                    } else {
                        Text("Unknown")
                    }
                }
                LabeledContent("User") { UserLabel(userMode: session.userMode) }
                LabeledContent("Puffs", value: session.entries.count, format: .number)
                LabeledContent("Length", value: DurationText.long(session.durationMs))
                LabeledContent("Active time", value: DurationText.seconds(session.activeMs))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if session.start.quality == .backfilled {
                        Text("The start time is estimated.")
                    }
                    if session.isPossiblyPartial {
                        Text("Possibly incomplete: there may be earlier or nearby puffs that the app never received.")
                    }
                }
            }
            if session.entries.count > 1 {
                Section("Timeline") { SessionTimeline(session: session) }
            }
            Section("Puffs") {
                ForEach(session.entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            // Relative, so it also works for sessions without a date.
                            Text(verbatim: "+\(DurationText.long(entry.offsetMs))")
                            Spacer()
                            Text(DurationText.seconds(entry.event.record.durationMs))
                        }
                        .monospacedDigit()
                        if entry.offsetMs > 0, let gapMs = entry.gapMs {
                            Text("After a pause of \(DurationText.long(gapMs))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Puffs drawn to scale along the session. The list below it has the same data as text.
private struct SessionTimeline: View {
    let session: PuffSession

    private static let height: CGFloat = 20
    /// Short puffs in a long session would otherwise be invisible.
    private static let minimumWidth: CGFloat = 4

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let scale = geometry.size.width / CGFloat(max(session.durationMs, 1))
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color(.separator))
                        .frame(height: 1)
                    ForEach(session.entries) { entry in
                        let width = max(CGFloat(entry.event.record.durationMs) * scale, Self.minimumWidth)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(session.userMode.color)
                            .frame(width: width, height: Self.height)
                            .offset(x: min(CGFloat(entry.offsetMs) * scale, geometry.size.width - width))
                    }
                }
            }
            .frame(height: Self.height)
            HStack {
                Text(DurationText.long(0))
                Spacer()
                Text(DurationText.long(session.durationMs))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}
