import Foundation

/// How confident the app is that it holds everything the accessory recorded.
enum CoverageState: String, Sendable, Codable {
    case observed
    /// The cursor fell behind the oldest retained event. Rows may have been overwritten,
    /// but ID gaps are also legitimate, so no loss count can be derived.
    case possibleGap
    case unknown
    case identityConflict
}

/// One continuous sequence of record IDs of a profile. A deep reset, memory swap or
/// identity conflict starts a new generation; a normal reboot does not.
struct DeviceGeneration: Sendable, Hashable, Identifiable {
    let id: UUID
    let deviceID: UUID
    let createdAt: Date
    var archivedAt: Date?
    /// Last event ID durably stored by the app. Must be saved in the same transaction as
    /// the events it covers, and never moves backwards.
    var lastCommittedCursor: Int64 = 0
    var lastObservedBounds: HistoryBounds?
    var lastObservedRecordID: Int64?
    var coverage: CoverageState = .unknown
    /// Set before synchronizing the clock so an interrupted history re-read is resumed.
    var needsHistoryRefresh = false
}
