import Foundation

/// Who the puff is attributed to, as selected with the physical button when the event started.
enum UserMode: String, Sendable, Codable, CaseIterable {
    case personal = "PERSONAL"
    case guest = "GUEST"
}

/// An optical activation exactly as the accessory describes it, before the app
/// attaches it to a local device profile. It does not prove inhalation.
struct PuffRecord: Sendable, Hashable {
    /// Record sequence within one device generation. Gaps are legitimate: clock anchors
    /// and resets consume IDs too.
    let eventID: Int64
    /// Power-on session of the accessory. Not an identity, and it may repeat if a
    /// previous power-on never wrote a record.
    let bootID: Int64
    /// Milliseconds since power-on. Wraps at 2^32 and is nil when the anchor was lost.
    let startUptimeMs: Int64?
    let durationMs: Int64
    let userMode: UserMode
    let time: EventTime
}
