import Foundation

/// Consecutive puffs of one user, close together in time. Always derived from the events,
/// never stored: it depends on the chosen gap.
struct PuffSession: Sendable, Hashable, Identifiable {
    struct Entry: Sendable, Hashable, Identifiable {
        let event: PuffEvent
        /// From the end of the previous event to the start of this one. For the first
        /// entry, the previous event belongs to another session.
        let gapMs: Int64?
        /// From the start of the session.
        let offsetMs: Int64

        var id: PuffEventKey { event.id }
    }

    /// Never empty.
    let entries: [Entry]
    /// Events before, inside or after it may be missing.
    let isPossiblyPartial: Bool

    /// Stable only while the gap and the stored history do not change.
    var id: PuffEventKey { entries[0].id }
    var userMode: UserMode { entries[0].event.record.userMode }
    /// Unknown if the first event has no date.
    var start: EventTime { entries[0].event.record.time }
    var activeMs: Int64 { entries.reduce(0) { $0 + $1.event.record.durationMs } }
    /// From the start of the first event to the end of the last one.
    var durationMs: Int64 {
        let last = entries[entries.count - 1]
        return last.offsetMs + last.event.record.durationMs
    }
}

extension PuffRecord {
    private static let uptimeWrap: Int64 = 1 << 32
    private static let longestComparableGap: Int64 = (1 << 31) - 1

    /// Time from the end of `previous` to the start of this event, or nil if the two cannot
    /// be compared. Prefers the uptime, which clock corrections do not affect.
    func gap(since previous: PuffRecord) -> Int64? {
        guard bootID == previous.bootID else { return nil }
        if let start = startUptimeMs, let previousStart = previous.startUptimeMs {
            let elapsed = (start - previousStart - previous.durationMs) % Self.uptimeWrap
            let gap = elapsed < 0 ? elapsed + Self.uptimeWrap : elapsed
            if gap <= Self.longestComparableGap { return gap }
        }
        if let start = time.epochMs, let previousStart = previous.time.epochMs {
            let gap = start - previousStart - previous.durationMs
            if gap >= 0 { return gap }
        }
        return nil
    }
}

enum SessionBuilder {
    /// Groups events the way the firmware does. A session ends when the accessory restarts,
    /// the user changes, the gap reaches `gapMs` or cannot be known.
    ///
    /// Filter by user afterwards, not before: otherwise two personal sessions separated by a
    /// guest would become one.
    /// - Parameters:
    ///   - events: Events of a single generation, in any order.
    ///   - mayHaveLostEvents: Whether unread events of this generation may have been lost.
    static func sessions(from events: [PuffEvent], gapMs: Int64, mayHaveLostEvents: Bool) -> [PuffSession] {
        // By ID, since dates can go backwards when the clock is corrected.
        let events = events.sorted { $0.record.eventID < $1.record.eventID }
        var sessions: [PuffSession] = []
        var entries: [PuffSession.Entry] = []
        var isPartial = false

        for (index, event) in events.enumerated() {
            let previous = index > 0 ? events[index - 1].record : nil
            let gap = previous.flatMap(event.record.gap(since:))
            // Clock anchors also skip IDs, so a jump alone proves nothing.
            let mayFollowLoss = if let previous {
                mayHaveLostEvents && event.record.eventID > previous.eventID + 1
            } else {
                event.record.eventID > 1
            }
            if let previous, let gap, gap < gapMs, previous.userMode == event.record.userMode, let last = entries.last {
                let offset = last.offsetMs + previous.durationMs + gap
                entries.append(PuffSession.Entry(event: event, gapMs: gap, offsetMs: offset))
                isPartial = isPartial || mayFollowLoss
            } else {
                if !entries.isEmpty {
                    sessions.append(PuffSession(entries: entries, isPossiblyPartial: isPartial || mayFollowLoss))
                }
                entries = [PuffSession.Entry(event: event, gapMs: gap, offsetMs: 0)]
                isPartial = mayFollowLoss
            }
        }
        if !entries.isEmpty {
            sessions.append(PuffSession(entries: entries, isPossiblyPartial: isPartial))
        }
        return sessions
    }
}
