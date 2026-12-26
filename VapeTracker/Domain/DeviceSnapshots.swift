import Foundation

/// Limits of the event history currently visible on the accessory.
struct HistoryBounds: Sendable, Hashable, Codable {
    /// Nil when no events are retained.
    let oldestEventID: Int64?
    let newestEventID: Int64?
    /// Last reset marker still retained. Nil does not prove that no reset ever happened,
    /// because the marker can rotate out.
    let resetID: Int64?
}

/// Identity and capabilities reported by the accessory.
struct DeviceInfo: Sendable, Hashable, Codable {
    let protocolVersion: Int
    let firmwareVersion: String
    let hardwareID: String?
    let board: String
    let bootID: Int64
    let isClockSynced: Bool
    /// Total storage positions, shared by events and internal markers.
    let recordSlots: Int
    let retainedEventCount: Int
    let bounds: HistoryBounds
    /// Includes clock anchors, resets and migrations. Not usable as an event cursor.
    let lastRecordID: Int64
    let maxPageSize: Int
}

/// Totals accumulated by the accessory since its last reset. Kept apart from locally
/// stored events: snapshots must never be added up.
struct DeviceStats: Sendable, Hashable {
    let personalCount: Int64
    let guestCount: Int64
    let personalDurationMs: Int64
    let guestDurationMs: Int64
    let currentMode: UserMode
}

/// The accessory's clock. Only valid for its current power-on.
enum DeviceClock: Sendable, Hashable {
    case unsynced
    case synced(epochMs: Int64)
}

struct DeviceConfiguration: Sendable, Hashable {
    static let defaultSessionGapMs: Int64 = 300_000

    let sessionGapMs: Int64
    let allowedSessionGapMs: ClosedRange<Int64>
}

/// Receipt for a cursor. Informational: the accessory deletes nothing and forgets it on reboot.
struct CursorAcknowledgement: Sendable, Hashable {
    let receivedCursor: Int64
    let highestCursor: Int64
    let isPersistent: Bool
}

/// One validated page of history.
struct EventPage: Sendable, Hashable {
    let records: [PuffRecord]
    /// Cursor to request the next page with, and to commit along with `records`.
    let nextCursor: Int64
    let hasMore: Bool
    let bounds: HistoryBounds
    /// The requested cursor is older than the oldest retained event. A warning about
    /// coverage, not proof of lost puffs.
    let isCursorBeforeRetained: Bool
}
