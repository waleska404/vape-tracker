import Foundation

extension StoredProfile {
    convenience init(_ profile: DeviceProfile) throws {
        self.init(
            id: profile.id,
            displayName: profile.displayName,
            source: profile.source.rawValue,
            currentGenerationID: profile.currentGenerationID,
            createdAt: profile.createdAt
        )
        try apply(profile)
    }

    /// Copies the fields that may change after creation, except the current generation.
    func apply(_ profile: DeviceProfile) throws {
        displayName = profile.displayName
        hardwareID = profile.hardwareID
        lastObservedInfo = try profile.lastObservedInfo.map(JSONEncoder().encode)
        lastConnectedAt = profile.lastConnectedAt
        lastSuccessfulSyncAt = profile.lastSuccessfulSyncAt
        archivedAt = profile.archivedAt
    }

    func domainModel() throws -> DeviceProfile {
        guard let source = ProfileSource(rawValue: source) else { throw RepositoryError.unreadableData }
        return DeviceProfile(
            id: id,
            displayName: displayName,
            source: source,
            hardwareID: hardwareID,
            currentGenerationID: currentGenerationID,
            // Losing an outdated cache is harmless; failing to open the profile is not.
            lastObservedInfo: lastObservedInfo.flatMap { try? JSONDecoder().decode(DeviceInfo.self, from: $0) },
            createdAt: createdAt,
            lastConnectedAt: lastConnectedAt,
            lastSuccessfulSyncAt: lastSuccessfulSyncAt,
            archivedAt: archivedAt
        )
    }
}

extension StoredGeneration {
    func observe(_ bounds: HistoryBounds) {
        hasObservedBounds = true
        oldestEventID = bounds.oldestEventID
        newestEventID = bounds.newestEventID
        // The marker rotates out; the reset it recorded still happened.
        resetID = bounds.resetID ?? resetID
    }

    func domainModel() throws -> DeviceGeneration {
        guard let coverage = CoverageState(rawValue: coverage) else { throw RepositoryError.unreadableData }
        return DeviceGeneration(
            id: id,
            deviceID: deviceID,
            createdAt: createdAt,
            archivedAt: archivedAt,
            lastCommittedCursor: lastCommittedCursor,
            lastObservedBounds: hasObservedBounds
                ? HistoryBounds(oldestEventID: oldestEventID, newestEventID: newestEventID, resetID: resetID)
                : nil,
            lastObservedRecordID: lastObservedRecordID,
            coverage: coverage,
            needsHistoryRefresh: needsHistoryRefresh
        )
    }
}

extension StoredEvent {
    /// Applies a merge, which can only add an uptime or improve the date.
    func enrich(with record: PuffRecord, at date: Date) {
        startUptimeMs = record.startUptimeMs
        epochMs = record.time.epochMs
        timeQuality = record.time.quality.rawValue
        lastUpdatedAt = date
    }

    func domainModel() throws -> PuffEvent {
        guard let userMode = UserMode(rawValue: userMode),
              let quality = TimeQuality(rawValue: timeQuality),
              let source = EventSource(rawValue: source)
        else {
            throw RepositoryError.unreadableData
        }
        let time: EventTime = switch (quality, epochMs) {
        case (.unknown, nil): .unknown
        case (.backfilled, let epochMs?): .backfilled(epochMs: epochMs)
        case (.synced, let epochMs?): .synced(epochMs: epochMs)
        default: throw RepositoryError.unreadableData
        }
        return PuffEvent(
            deviceID: deviceID,
            generationID: generationID,
            record: PuffRecord(
                eventID: eventID,
                bootID: bootID,
                startUptimeMs: startUptimeMs,
                durationMs: durationMs,
                userMode: userMode,
                time: time
            ),
            source: source,
            importedAt: importedAt,
            lastUpdatedAt: lastUpdatedAt
        )
    }
}

extension StoredSnapshots {
    func domainModel() -> DeviceSnapshots {
        let decoder = JSONDecoder()
        return DeviceSnapshots(
            stats: stats.flatMap { try? decoder.decode(StatsSnapshot.self, from: $0) },
            configuration: configuration.flatMap { try? decoder.decode(ConfigurationSnapshot.self, from: $0) }
        )
    }
}
