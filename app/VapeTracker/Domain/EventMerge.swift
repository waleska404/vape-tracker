import Foundation

/// A stored record and a newly received one, with the same ID, disagree on something that
/// can never change. They most likely come from different devices or generations.
struct EventConflict: Error, Sendable, Hashable {
    enum Field: Sendable, Hashable {
        case eventID, bootID, startUptime, duration, userMode
    }

    let eventID: Int64
    let field: Field
}

/// Result of receiving a record the app already has.
struct MergedRecord: Sendable, Hashable {
    let record: PuffRecord
    /// The accessory reported a different date of no better quality. The stored one was
    /// kept, so past statistics do not change without explanation.
    let hasDateConflict: Bool
}

extension PuffRecord {
    /// Combines this stored record with a newer reading of it, keeping the richest data.
    /// The accessory forgets dates and uptimes when a clock anchor rotates out; the app
    /// does not.
    func merging(_ incoming: PuffRecord) throws(EventConflict) -> MergedRecord {
        func conflict(_ field: EventConflict.Field) -> EventConflict {
            EventConflict(eventID: eventID, field: field)
        }
        guard incoming.eventID == eventID else { throw conflict(.eventID) }
        guard incoming.bootID == bootID else { throw conflict(.bootID) }
        guard incoming.durationMs == durationMs else { throw conflict(.duration) }
        guard incoming.userMode == userMode else { throw conflict(.userMode) }
        if let startUptimeMs, let other = incoming.startUptimeMs, startUptimeMs != other {
            throw conflict(.startUptime)
        }

        let improvesTime = incoming.time.quality.rank > time.quality.rank
        let hasDateConflict = if !improvesTime, let other = incoming.time.epochMs {
            other != time.epochMs
        } else {
            false
        }
        return MergedRecord(
            record: PuffRecord(
                eventID: eventID,
                bootID: bootID,
                startUptimeMs: startUptimeMs ?? incoming.startUptimeMs,
                durationMs: durationMs,
                userMode: userMode,
                time: improvesTime ? incoming.time : time
            ),
            hasDateConflict: hasDateConflict
        )
    }
}

private extension TimeQuality {
    var rank: Int {
        switch self {
        case .unknown: 0
        case .backfilled: 1
        case .synced: 2
        }
    }
}
