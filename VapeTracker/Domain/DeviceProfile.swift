import Foundation

enum ProfileSource: String, Sendable, Codable {
    case demo
    case hardware
    case imported
}

/// An accessory as the user knows it. `id` is created by the app and is the only stable
/// identity available today: the V0.8 firmware reports `device_id: null`.
struct DeviceProfile: Sendable, Hashable, Identifiable {
    let id: UUID
    var displayName: String
    let source: ProfileSource
    /// Physical ID reported by the firmware. Always nil on the Mega prototype.
    var hardwareID: String?
    var currentGenerationID: UUID
    var lastObservedInfo: DeviceInfo?
    let createdAt: Date
    var lastConnectedAt: Date?
    var lastSuccessfulSyncAt: Date?
    var archivedAt: Date?
}
