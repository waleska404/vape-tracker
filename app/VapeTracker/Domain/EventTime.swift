import Foundation

/// Where an event's absolute time comes from.
enum TimeQuality: String, Sendable, Codable, CaseIterable {
    /// The accessory's clock was synchronized when the event was recorded.
    case synced = "SYNCED"
    /// Reconstructed from a later clock anchor of the same power-on.
    case backfilled = "BACKFILLED"
    /// Not recoverable from the available information.
    case unknown = "UNKNOWN"
}

/// Absolute start time and its quality. A dated event without a date, or an unknown one
/// with a date, cannot be represented.
enum EventTime: Sendable, Hashable {
    case unknown
    case backfilled(epochMs: Int64)
    case synced(epochMs: Int64)

    var quality: TimeQuality {
        switch self {
        case .unknown: .unknown
        case .backfilled: .backfilled
        case .synced: .synced
        }
    }

    /// Unix time in milliseconds, UTC.
    var epochMs: Int64? {
        switch self {
        case .unknown: nil
        case .backfilled(let epochMs), .synced(let epochMs): epochMs
        }
    }

    var date: Date? {
        epochMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }
}
