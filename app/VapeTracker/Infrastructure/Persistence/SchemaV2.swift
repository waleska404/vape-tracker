import Foundation
import SwiftData

/// Adds the last statistics and configuration read from each accessory.
enum SchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { SchemaV1.models + [StoredSnapshots.self] }

    /// Latest values only, as JSON. They are never queried and can be read again.
    @Model
    final class StoredSnapshots {
        @Attribute(.unique) var deviceID: UUID
        var stats: Data?
        var configuration: Data?

        init(deviceID: UUID) {
            self.deviceID = deviceID
        }
    }
}

enum MigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self] }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self)]
    }
}

typealias CurrentSchema = SchemaV2
typealias StoredProfile = SchemaV1.StoredProfile
typealias StoredGeneration = SchemaV1.StoredGeneration
typealias StoredEvent = SchemaV1.StoredEvent
typealias StoredSnapshots = SchemaV2.StoredSnapshots
