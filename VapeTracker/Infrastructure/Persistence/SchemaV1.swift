import Foundation
import SwiftData

/// First version of the local database. Once released, never edit it: add `SchemaV2` and
/// a migration stage.
enum SchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [StoredProfile.self, StoredGeneration.self, StoredEvent.self]
    }

    @Model
    final class StoredProfile {
        @Attribute(.unique) var id: UUID
        var displayName: String
        var source: String
        var hardwareID: String?
        var currentGenerationID: UUID
        /// JSON. A cache of what the accessory last reported, refreshed on every connection.
        var lastObservedInfo: Data?
        var createdAt: Date
        var lastConnectedAt: Date?
        var lastSuccessfulSyncAt: Date?
        var archivedAt: Date?

        init(id: UUID, displayName: String, source: String, currentGenerationID: UUID, createdAt: Date) {
            self.id = id
            self.displayName = displayName
            self.source = source
            self.currentGenerationID = currentGenerationID
            self.createdAt = createdAt
        }
    }

    @Model
    final class StoredGeneration {
        @Attribute(.unique) var id: UUID
        var deviceID: UUID
        var createdAt: Date
        var archivedAt: Date?
        var lastCommittedCursor: Int64
        /// Distinguishes "never observed" from "observed with no events".
        var hasObservedBounds: Bool
        var oldestEventID: Int64?
        var newestEventID: Int64?
        var resetID: Int64?
        var lastObservedRecordID: Int64?
        var coverage: String
        var needsHistoryRefresh: Bool

        init(_ generation: DeviceGeneration) {
            id = generation.id
            deviceID = generation.deviceID
            createdAt = generation.createdAt
            archivedAt = generation.archivedAt
            lastCommittedCursor = generation.lastCommittedCursor
            hasObservedBounds = generation.lastObservedBounds != nil
            oldestEventID = generation.lastObservedBounds?.oldestEventID
            newestEventID = generation.lastObservedBounds?.newestEventID
            resetID = generation.lastObservedBounds?.resetID
            lastObservedRecordID = generation.lastObservedRecordID
            coverage = generation.coverage.rawValue
            needsHistoryRefresh = generation.needsHistoryRefresh
        }
    }

    @Model
    final class StoredEvent {
        /// `PuffEventKey.description`. SwiftData has no compound unique constraints on iOS 17.
        @Attribute(.unique) var key: String
        var deviceID: UUID
        var generationID: UUID
        var eventID: Int64
        var bootID: Int64
        var startUptimeMs: Int64?
        var epochMs: Int64?
        var timeQuality: String
        var durationMs: Int64
        var userMode: String
        var source: String
        var importedAt: Date
        var lastUpdatedAt: Date

        init(_ event: PuffEvent) {
            key = event.id.description
            deviceID = event.deviceID
            generationID = event.generationID
            eventID = event.record.eventID
            bootID = event.record.bootID
            startUptimeMs = event.record.startUptimeMs
            epochMs = event.record.time.epochMs
            timeQuality = event.record.time.quality.rawValue
            durationMs = event.record.durationMs
            userMode = event.record.userMode.rawValue
            source = event.source.rawValue
            importedAt = event.importedAt
            lastUpdatedAt = event.lastUpdatedAt
        }
    }
}

enum MigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

typealias StoredProfile = SchemaV1.StoredProfile
typealias StoredGeneration = SchemaV1.StoredGeneration
typealias StoredEvent = SchemaV1.StoredEvent
