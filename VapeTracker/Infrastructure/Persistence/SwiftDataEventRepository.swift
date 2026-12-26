import Foundation
import SwiftData

/// `EventRepository` on SwiftData.
///
/// Each operation uses its own context and saves at most once, at the end. An operation
/// that throws discards its context, so it leaves nothing half-written. The actor
/// serializes operations; use a single instance per database.
actor SwiftDataEventRepository: EventRepository {
    private let container: ModelContainer

    init(container: ModelContainer) {
        self.container = container
    }

    /// Opens the database at `url`, or a temporary one in memory. If it cannot be opened,
    /// this throws and leaves the file untouched: never delete it to recover.
    init(url: URL?, allowsSave: Bool = true) throws {
        let schema = Schema(versionedSchema: CurrentSchema.self)
        let configuration = if let url {
            ModelConfiguration(schema: schema, url: url, allowsSave: allowsSave, cloudKitDatabase: .none)
        } else {
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        container = try ModelContainer(for: schema, migrationPlan: MigrationPlan.self, configurations: configuration)
    }

    // MARK: Profiles

    func create(_ profile: DeviceProfile, with generation: DeviceGeneration) throws {
        guard generation.deviceID == profile.id, profile.currentGenerationID == generation.id else {
            throw RepositoryError.generationMismatch
        }
        let context = makeContext()
        // Checked by hand because SwiftData overwrites on a unique collision.
        guard try storedProfile(profile.id, in: context) == nil,
              try storedGeneration(generation.id, in: context) == nil
        else {
            throw RepositoryError.alreadyExists
        }
        context.insert(try StoredProfile(profile))
        context.insert(StoredGeneration(generation))
        try context.save()
    }

    func profiles() throws -> [DeviceProfile] {
        let descriptor = FetchDescriptor<StoredProfile>(sortBy: [SortDescriptor(\.createdAt)])
        return try makeContext().fetch(descriptor).map { try $0.domainModel() }
    }

    func profile(_ id: UUID) throws -> DeviceProfile? {
        try storedProfile(id, in: makeContext())?.domainModel()
    }

    func update(_ profile: DeviceProfile) throws {
        let context = makeContext()
        guard let stored = try storedProfile(profile.id, in: context) else {
            throw RepositoryError.profileNotFound
        }
        try stored.apply(profile)
        try context.save()
    }

    func delete(profile id: UUID) throws {
        let context = makeContext()
        guard let profile = try storedProfile(id, in: context) else { throw RepositoryError.profileNotFound }
        // Row by row and not as a batch: it all has to be part of the same save.
        try context.fetch(FetchDescriptor<StoredEvent>(predicate: #Predicate { $0.deviceID == id }))
            .forEach(context.delete)
        try context.fetch(FetchDescriptor<StoredGeneration>(predicate: #Predicate { $0.deviceID == id }))
            .forEach(context.delete)
        try context.fetch(FetchDescriptor<StoredSnapshots>(predicate: #Predicate { $0.deviceID == id }))
            .forEach(context.delete)
        context.delete(profile)
        try context.save()
    }

    // MARK: Generations

    func generation(_ id: UUID) throws -> DeviceGeneration? {
        try storedGeneration(id, in: makeContext())?.domainModel()
    }

    func startGeneration(_ generation: DeviceGeneration) throws {
        let context = makeContext()
        guard let profile = try storedProfile(generation.deviceID, in: context) else {
            throw RepositoryError.profileNotFound
        }
        guard try storedGeneration(generation.id, in: context) == nil else {
            throw RepositoryError.alreadyExists
        }
        guard let previous = try storedGeneration(profile.currentGenerationID, in: context) else {
            throw RepositoryError.generationNotFound
        }
        previous.archivedAt = generation.createdAt
        profile.currentGenerationID = generation.id
        context.insert(StoredGeneration(generation))
        try context.save()
    }

    func observe(_ info: DeviceInfo, generation id: UUID, at date: Date) throws {
        let context = makeContext()
        let generation = try writableGeneration(id, in: context)
        guard let profile = try storedProfile(generation.deviceID, in: context) else {
            throw RepositoryError.profileNotFound
        }
        profile.lastObservedInfo = try JSONEncoder().encode(info)
        profile.lastConnectedAt = date
        profile.hardwareID = profile.hardwareID ?? info.hardwareID

        let wasSeenBefore = generation.lastObservedRecordID != nil
        if wasSeenBefore, let resetID = info.bounds.resetID, resetID != generation.resetID,
           resetID > generation.lastCommittedCursor + 1 {
            generation.noteGap()
        }
        generation.observe(info.bounds)
        generation.lastObservedRecordID = info.lastRecordID
        try context.save()
    }

    func markIdentityConflict(generation id: UUID) throws {
        let context = makeContext()
        try writableGeneration(id, in: context).coverage = CoverageState.identityConflict.rawValue
        try context.save()
    }

    func setNeedsHistoryRefresh(_ isNeeded: Bool, generation id: UUID) throws {
        let context = makeContext()
        try writableGeneration(id, in: context).needsHistoryRefresh = isNeeded
        try context.save()
    }

    // MARK: Events

    func commit(
        _ page: EventPage, requestedAfter requestedCursor: Int64, generation id: UUID, at date: Date
    ) throws -> PageCommit {
        let context = makeContext()
        let generation = try writableGeneration(id, in: context)
        guard requestedCursor <= generation.lastCommittedCursor else {
            throw RepositoryError.pageSkipsEvents
        }
        guard let profile = try storedProfile(generation.deviceID, in: context) else {
            throw RepositoryError.profileNotFound
        }
        let source = try profile.domainModel().source.eventSource

        let received = page.records.map {
            PuffEvent(
                deviceID: generation.deviceID, generationID: id, record: $0,
                source: source, importedAt: date, lastUpdatedAt: date
            )
        }
        let keys = received.map(\.id.description)
        let matches = try context.fetch(FetchDescriptor<StoredEvent>(predicate: #Predicate { keys.contains($0.key) }))
        let storedByKey = Dictionary(uniqueKeysWithValues: matches.map { ($0.key, $0) })

        var insertedCount = 0
        var enrichedCount = 0
        var dateConflictIDs: [Int64] = []
        for event in received {
            guard let stored = storedByKey[event.id.description] else {
                context.insert(StoredEvent(event))
                insertedCount += 1
                continue
            }
            let current = try stored.domainModel().record
            let merged = try current.merging(event.record)
            if merged.hasDateConflict { dateConflictIDs.append(current.eventID) }
            if merged.record != current {
                stored.enrich(with: merged.record, at: date)
                enrichedCount += 1
            }
        }

        // Same test as `isCursorBeforeRetained`, but against what is stored: that flag is
        // about the requested cursor, which goes back to 0 when history is read again.
        if generation.lastCommittedCursor > 0, let oldest = page.bounds.oldestEventID,
           generation.lastCommittedCursor < oldest {
            generation.noteGap()
        }
        generation.observe(page.bounds)
        generation.lastCommittedCursor = max(generation.lastCommittedCursor, page.nextCursor)
        try context.save()

        return PageCommit(
            insertedCount: insertedCount,
            enrichedCount: enrichedCount,
            dateConflictIDs: dateConflictIDs,
            committedCursor: generation.lastCommittedCursor
        )
    }

    func eventCount(generation id: UUID) throws -> Int {
        try makeContext().fetchCount(FetchDescriptor<StoredEvent>(predicate: #Predicate { $0.generationID == id }))
    }

    func eventCount(device id: UUID) throws -> Int {
        try makeContext().fetchCount(FetchDescriptor<StoredEvent>(predicate: #Predicate { $0.deviceID == id }))
    }

    func events(generation id: UUID) throws -> [PuffEvent] {
        let descriptor = FetchDescriptor<StoredEvent>(
            predicate: #Predicate { $0.generationID == id },
            sortBy: [SortDescriptor(\.eventID)]
        )
        return try makeContext().fetch(descriptor).map { try $0.domainModel() }
    }

    func event(before eventID: Int64, generation id: UUID) throws -> PuffEvent? {
        var descriptor = FetchDescriptor<StoredEvent>(
            predicate: #Predicate { $0.generationID == id && $0.eventID < eventID },
            sortBy: [SortDescriptor(\.eventID, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try makeContext().fetch(descriptor).first?.domainModel()
    }

    func datedEvents(device id: UUID, in dates: Range<Date>?) throws -> [PuffEvent] {
        try makeContext().fetch(Self.datedEvents(device: id, in: dates)).map { try $0.domainModel() }
    }

    func latestEvents(device id: UUID, in dates: Range<Date>, limit: Int) throws -> [PuffEvent] {
        var descriptor = Self.datedEvents(device: id, in: dates)
        descriptor.sortBy = [SortDescriptor(\.epochMs, order: .reverse)]
        descriptor.fetchLimit = limit
        return try makeContext().fetch(descriptor).map { try $0.domainModel() }
    }

    private static func datedEvents(device id: UUID, in dates: Range<Date>?) -> FetchDescriptor<StoredEvent> {
        let lower = dates.map { epochMs($0.lowerBound) } ?? .min
        let upper = dates.map { epochMs($0.upperBound) } ?? .max
        return FetchDescriptor<StoredEvent>(predicate: #Predicate { event in
            // SwiftData cannot translate a forced unwrap.
            if let epochMs = event.epochMs {
                event.deviceID == id && epochMs >= lower && epochMs < upper
            } else {
                false
            }
        })
    }

    func undatedEvents(device id: UUID) throws -> [PuffEvent] {
        let descriptor = FetchDescriptor<StoredEvent>(predicate: #Predicate {
            $0.deviceID == id && $0.epochMs == nil
        })
        return try makeContext().fetch(descriptor).map { try $0.domainModel() }
    }

    func firstEventDate(device id: UUID) throws -> Date? {
        var descriptor = FetchDescriptor<StoredEvent>(
            predicate: #Predicate { $0.deviceID == id && $0.epochMs != nil },
            sortBy: [SortDescriptor(\.epochMs)]
        )
        descriptor.fetchLimit = 1
        return try makeContext().fetch(descriptor).first?.domainModel().record.time.date
    }

    private static func epochMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: Snapshots

    func completeSync(
        stats: StatsSnapshot, configuration: ConfigurationSnapshot, endsRefresh: Bool,
        generation id: UUID, at date: Date
    ) throws {
        let context = makeContext()
        let generation = try writableGeneration(id, in: context)
        guard let profile = try storedProfile(generation.deviceID, in: context) else {
            throw RepositoryError.profileNotFound
        }
        if endsRefresh { generation.needsHistoryRefresh = false }
        switch CoverageState(rawValue: generation.coverage) {
        case .unknown: generation.coverage = CoverageState.observed.rawValue
        case .identityConflict: generation.coverage = CoverageState.possibleGap.rawValue
        case .observed, .possibleGap, nil: break
        }
        profile.lastSuccessfulSyncAt = date
        let snapshots = try storedSnapshots(profile.id, in: context)
        snapshots.stats = try JSONEncoder().encode(stats)
        snapshots.configuration = try JSONEncoder().encode(configuration)
        try context.save()
    }

    func save(_ configuration: ConfigurationSnapshot, device id: UUID) throws {
        let context = makeContext()
        guard try storedProfile(id, in: context) != nil else { throw RepositoryError.profileNotFound }
        try storedSnapshots(id, in: context).configuration = try JSONEncoder().encode(configuration)
        try context.save()
    }

    func snapshots(device id: UUID) throws -> DeviceSnapshots {
        try storedSnapshots(id, in: makeContext()).domainModel()
    }

    // MARK: Helpers

    private func makeContext() -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func storedProfile(_ id: UUID, in context: ModelContext) throws -> StoredProfile? {
        try context.fetch(FetchDescriptor<StoredProfile>(predicate: #Predicate { $0.id == id })).first
    }

    private func storedGeneration(_ id: UUID, in context: ModelContext) throws -> StoredGeneration? {
        try context.fetch(FetchDescriptor<StoredGeneration>(predicate: #Predicate { $0.id == id })).first
    }

    /// The device's row, inserted into `context` if it has none yet.
    private func storedSnapshots(_ deviceID: UUID, in context: ModelContext) throws -> StoredSnapshots {
        let descriptor = FetchDescriptor<StoredSnapshots>(predicate: #Predicate { $0.deviceID == deviceID })
        if let stored = try context.fetch(descriptor).first { return stored }
        let created = StoredSnapshots(deviceID: deviceID)
        context.insert(created)
        return created
    }

    private func writableGeneration(_ id: UUID, in context: ModelContext) throws -> StoredGeneration {
        guard let generation = try storedGeneration(id, in: context) else {
            throw RepositoryError.generationNotFound
        }
        guard generation.archivedAt == nil else { throw RepositoryError.generationArchived }
        return generation
    }
}

private extension StoredGeneration {
    func noteGap() {
        guard coverage != CoverageState.identityConflict.rawValue else { return }
        coverage = CoverageState.possibleGap.rawValue
    }
}

private extension ProfileSource {
    var eventSource: EventSource {
        switch self {
        case .demo: .demo
        case .hardware: .device
        case .imported: .csv
        }
    }
}
