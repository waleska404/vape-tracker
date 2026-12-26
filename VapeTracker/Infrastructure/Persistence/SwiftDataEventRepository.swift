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
        let schema = Schema(versionedSchema: SchemaV1.self)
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

        // Events up to the committed cursor are already here, even if the page was
        // requested from further back to read history again.
        if page.isCursorBeforeRetained, let oldest = page.bounds.oldestEventID,
           generation.lastCommittedCursor < oldest,
           generation.coverage != CoverageState.identityConflict.rawValue {
            generation.coverage = CoverageState.possibleGap.rawValue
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

    func events(generation id: UUID) throws -> [PuffEvent] {
        let descriptor = FetchDescriptor<StoredEvent>(
            predicate: #Predicate { $0.generationID == id },
            sortBy: [SortDescriptor(\.eventID)]
        )
        return try makeContext().fetch(descriptor).map { try $0.domainModel() }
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

    private func writableGeneration(_ id: UUID, in context: ModelContext) throws -> StoredGeneration {
        guard let generation = try storedGeneration(id, in: context) else {
            throw RepositoryError.generationNotFound
        }
        guard generation.archivedAt == nil else { throw RepositoryError.generationArchived }
        return generation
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
