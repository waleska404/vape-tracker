import Foundation

enum EventSource: String, Sendable, Codable {
    case device
    case demo
    case csv
}

/// Identity of an event in the app. Device record IDs only mean something within one
/// generation of one local profile.
struct PuffEventKey: Sendable, Hashable, CustomStringConvertible {
    let deviceID: UUID
    let generationID: UUID
    let eventID: Int64

    var description: String {
        "\(deviceID.uuidString):\(generationID.uuidString):\(eventID)"
    }
}

/// A record stored by the app for a given profile and generation.
struct PuffEvent: Sendable, Hashable, Identifiable {
    let deviceID: UUID
    let generationID: UUID
    var record: PuffRecord
    let source: EventSource
    /// When the app received the record. Never a substitute for the event's own date.
    let importedAt: Date
    var lastUpdatedAt: Date

    var id: PuffEventKey {
        PuffEventKey(deviceID: deviceID, generationID: generationID, eventID: record.eventID)
    }
}
