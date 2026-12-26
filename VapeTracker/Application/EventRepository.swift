import Foundation

/// Local source of truth for profiles, generations, events and sync cursors.
protocol EventRepository: Sendable {
    /// Stores a new profile together with its first generation.
    func create(_ profile: DeviceProfile, with generation: DeviceGeneration) async throws
    func profiles() async throws -> [DeviceProfile]
    func profile(_ id: UUID) async throws -> DeviceProfile?
    /// Saves the mutable fields of an existing profile, except its current generation.
    func update(_ profile: DeviceProfile) async throws

    func generation(_ id: UUID) async throws -> DeviceGeneration?
    /// Archives the profile's current generation and makes `generation` the current one.
    /// Events of the archived generation are kept.
    func startGeneration(_ generation: DeviceGeneration) async throws
    /// Set before synchronizing the accessory's clock, and cleared only once the retained
    /// history has been read again in full.
    func setNeedsHistoryRefresh(_ isNeeded: Bool, generation id: UUID) async throws

    /// Stores a page and advances the cursor, or changes nothing at all.
    ///
    /// Rows already stored are merged, so repeating a page is safe. The cursor never moves
    /// backwards. Acknowledge the page to the accessory only after this returns.
    /// - Parameter requestedCursor: The cursor `page` was requested with.
    func commit(
        _ page: EventPage, requestedAfter requestedCursor: Int64, generation id: UUID, at date: Date
    ) async throws -> PageCommit

    /// Events of one generation in the order the accessory recorded them.
    func events(generation id: UUID) async throws -> [PuffEvent]
}

struct PageCommit: Sendable, Hashable {
    let insertedCount: Int
    /// Stored events that gained a date or an uptime.
    let enrichedCount: Int
    /// Events whose new date was discarded in favor of the stored one.
    let dateConflictIDs: [Int64]
    let committedCursor: Int64
}

enum RepositoryError: Error, Sendable, Hashable {
    case alreadyExists
    case profileNotFound
    case generationNotFound
    case generationMismatch
    case generationArchived
    /// The page starts after the committed cursor, so storing it would skip events.
    case pageSkipsEvents
    /// A stored row holds a value this version does not understand.
    case unreadableData
}
