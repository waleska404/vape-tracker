import Foundation

/// Whether the app may be missing events recorded since it started following the accessory.
/// Events overwritten before the first sync are outside its reach and not reflected here.
enum CoverageState: String, Sendable, Codable {
    /// Synchronized at least once with no sign of missing events.
    case observed
    /// Events may have been overwritten or reset before being read. ID gaps are also
    /// legitimate, so no loss count can be derived. It is never cleared.
    case possibleGap
    /// Not fully synchronized yet.
    case unknown
    /// The accessory's records do not match the stored ones. A later successful sync turns
    /// this into `possibleGap`.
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
