import Foundation

/// Local source of truth for profiles, generations, events and sync cursors.
protocol EventRepository: Sendable {
    /// Stores a new profile together with its first generation.
    func create(_ profile: DeviceProfile, with generation: DeviceGeneration) async throws
    func profiles() async throws -> [DeviceProfile]
    func profile(_ id: UUID) async throws -> DeviceProfile?
    /// Saves the mutable fields of an existing profile, except its current generation.
    func update(_ profile: DeviceProfile) async throws
    /// Permanently deletes a profile with all its generations, events, cursors and
    /// snapshots, or nothing at all. The accessory is not involved.
    func delete(profile id: UUID) async throws

    func generation(_ id: UUID) async throws -> DeviceGeneration?
    /// Archives the profile's current generation and makes `generation` the current one.
    /// Events of the archived generation are kept.
    func startGeneration(_ generation: DeviceGeneration) async throws
    /// Records what the accessory reported when it was identified. A reset that may have
    /// erased unread events is noted in the coverage.
    func observe(_ info: DeviceInfo, generation id: UUID, at date: Date) async throws
    func markIdentityConflict(generation id: UUID) async throws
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

    /// Closes a sync that reached the end of the history, saving everything at once.
    /// - Parameter endsRefresh: Whether the retained history was read from the beginning.
    func completeSync(
        stats: StatsSnapshot, configuration: ConfigurationSnapshot, endsRefresh: Bool,
        generation id: UUID, at date: Date
    ) async throws
    func save(_ configuration: ConfigurationSnapshot, device id: UUID) async throws
    func snapshots(device id: UUID) async throws -> DeviceSnapshots

    func eventCount(generation id: UUID) async throws -> Int
    /// Events of one generation in the order the accessory recorded them.
    func events(generation id: UUID) async throws -> [PuffEvent]
    /// The event recorded just before the given ID, if it is stored.
    func event(before eventID: Int64, generation id: UUID) async throws -> PuffEvent?

    // Across all generations of a profile, in no particular order.

    func eventCount(device id: UUID) async throws -> Int
    /// - Parameter dates: Limits the start of the event. Nil for any date.
    func datedEvents(device id: UUID, in dates: Range<Date>?) async throws -> [PuffEvent]
    /// The last events that start in `dates`, most recent first.
    func latestEvents(device id: UUID, in dates: Range<Date>, limit: Int) async throws -> [PuffEvent]
    func undatedEvents(device id: UUID) async throws -> [PuffEvent]
    func firstEventDate(device id: UUID) async throws -> Date?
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
