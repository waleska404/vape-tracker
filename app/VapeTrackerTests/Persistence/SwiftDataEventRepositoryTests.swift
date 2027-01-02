import Foundation
import SwiftData
import Testing
@testable import VapeTracker

struct SwiftDataEventRepositoryTests {
    private let start = Date(timeIntervalSince1970: 1_741_600_000)
    private let later = Date(timeIntervalSince1970: 1_741_700_000)

    // MARK: Helpers

    private func addProfile(
        to repository: SwiftDataEventRepository, source: ProfileSource = .hardware
    ) async throws -> DeviceProfile {
        let deviceID = UUID()
        let generation = DeviceGeneration(id: UUID(), deviceID: deviceID, createdAt: start)
        let profile = DeviceProfile(
            id: deviceID, displayName: "Prototype", source: source,
            currentGenerationID: generation.id, createdAt: start
        )
        try await repository.create(profile, with: generation)
        return profile
    }

    private func record(
        _ id: Int64, duration: Int64 = 1000, uptime: Int64? = 100, time: EventTime = .unknown
    ) -> PuffRecord {
        PuffRecord(eventID: id, bootID: 1, startUptimeMs: uptime, durationMs: duration, userMode: .personal, time: time)
    }

    private func page(
        _ records: [PuffRecord], next: Int64? = nil, oldest: Int64? = 1, newest: Int64? = 100,
        beforeRetained: Bool = false
    ) -> EventPage {
        EventPage(
            records: records, nextCursor: next ?? records.last?.eventID ?? 0, hasMore: false,
            bounds: HistoryBounds(oldestEventID: oldest, newestEventID: newest, resetID: nil),
            isCursorBeforeRetained: beforeRetained
        )
    }

    /// Both pages of the sample capture, decoded by the real client.
    private func samplePages() async throws -> [(after: Int64, page: EventPage)] {
        let client = ProtocolClient(transport: ScriptedTransport())
        try await client.connect()
        return [(0, try await client.events(after: 0, limit: 5)), (6, try await client.events(after: 6, limit: 5))]
    }

    private func withTemporaryStore(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory.appending(path: "test.store"))
    }

    // MARK: Deduplication and reopening

    @Test func downloadingTwiceKeepsNineEventsAfterReopening() async throws {
        try await withTemporaryStore { url in
            let pages = try await samplePages()
            var repository = try SwiftDataEventRepository(url: url)
            let profile = try await addProfile(to: repository)
            let generationID = profile.currentGenerationID

            for (after, page) in pages {
                let commit = try await repository.commit(page, requestedAfter: after, generation: generationID, at: start)
                #expect(commit.insertedCount == page.records.count)
                #expect(commit.committedCursor == page.nextCursor)
            }
            let firstDownload = try await repository.events(generation: generationID)

            repository = try SwiftDataEventRepository(url: url)
            #expect(try await repository.profiles() == [profile])
            #expect(try await repository.generation(generationID)?.lastCommittedCursor == 11)

            for (after, page) in pages {
                let commit = try await repository.commit(page, requestedAfter: after, generation: generationID, at: later)
                #expect(commit == PageCommit(insertedCount: 0, enrichedCount: 0, dateConflictIDs: [], committedCursor: 11))
            }
            let secondDownload = try await repository.events(generation: generationID)
            #expect(secondDownload == firstDownload)
            #expect(secondDownload.map(\.record) == pages.flatMap(\.page.records))
            #expect(secondDownload.allSatisfy { $0.importedAt == start && $0.source == .device })
        }
    }

    // MARK: Merging

    @Test func rereadingAddsDatesWithoutMovingTheCursorBack() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        _ = try await repository.commit(page([record(1), record(2), record(3)]), requestedAfter: 0, generation: id, at: start)

        let reread = page([record(1), record(2, time: .backfilled(epochMs: 5))])
        let commit = try await repository.commit(reread, requestedAfter: 0, generation: id, at: later)
        #expect(commit == PageCommit(insertedCount: 0, enrichedCount: 1, dateConflictIDs: [], committedCursor: 3))

        // The anchor rotates out and the accessory forgets the date again.
        _ = try await repository.commit(page([record(1), record(2, uptime: nil)]), requestedAfter: 0, generation: id, at: later)
        let events = try await repository.events(generation: id)
        #expect(events.map(\.record) == [record(1), record(2, time: .backfilled(epochMs: 5)), record(3)])
        #expect(events.map(\.lastUpdatedAt) == [start, later, start])
        #expect(events.allSatisfy { $0.importedAt == start })
    }

    @Test func aDifferentDateIsReportedAndDiscarded() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        let original = record(1, time: .synced(epochMs: 5))
        _ = try await repository.commit(page([original]), requestedAfter: 0, generation: id, at: start)
        let commit = try await repository.commit(
            page([record(1, time: .synced(epochMs: 9)), record(2)]), requestedAfter: 0, generation: id, at: later
        )
        #expect(commit == PageCommit(insertedCount: 1, enrichedCount: 0, dateConflictIDs: [1], committedCursor: 2))
        #expect(try await repository.events(generation: id).map(\.record) == [original, record(2)])
    }

    // MARK: Atomicity

    @Test func aConflictDiscardsTheWholePage() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        _ = try await repository.commit(page([record(1), record(3)]), requestedAfter: 0, generation: id, at: start)
        let events = try await repository.events(generation: id)
        let generation = try await repository.generation(id)

        // Rows before and after the conflicting one are valid on their own.
        let conflicting = page([
            record(1, time: .synced(epochMs: 5)), record(2), record(3, duration: 999), record(4),
        ], newest: 200)
        await #expect(throws: EventConflict(eventID: 3, field: .duration)) {
            try await repository.commit(conflicting, requestedAfter: 0, generation: id, at: later)
        }
        #expect(try await repository.events(generation: id) == events)
        #expect(try await repository.generation(id) == generation)
    }

    @Test func aFailedSaveKeepsNeitherEventsNorCursor() async throws {
        try await withTemporaryStore { url in
            let id = try await addProfile(to: SwiftDataEventRepository(url: url)).currentGenerationID

            let readOnly = try SwiftDataEventRepository(url: url, allowsSave: false)
            await #expect(throws: (any Error).self) {
                try await readOnly.commit(page([record(1)]), requestedAfter: 0, generation: id, at: start)
            }
            #expect(try await readOnly.events(generation: id).isEmpty)

            let reopened = try SwiftDataEventRepository(url: url)
            #expect(try await reopened.events(generation: id).isEmpty)
            #expect(try await reopened.generation(id)?.lastCommittedCursor == 0)
            #expect(try await reopened.commit(page([record(1)]), requestedAfter: 0, generation: id, at: start).insertedCount == 1)
        }
    }

    @Test func aPageThatSkipsEventsIsRejected() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        await #expect(throws: RepositoryError.pageSkipsEvents) {
            try await repository.commit(page([record(8)]), requestedAfter: 6, generation: id, at: start)
        }
        #expect(try await repository.events(generation: id).isEmpty)
    }

    // MARK: Coverage

    @Test func warnsAboutAPossibleGapOnlyWhenUnreadEventsMayBeLost() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        _ = try await repository.commit(page([record(1), record(9)]), requestedAfter: 0, generation: id, at: start)
        #expect(try await repository.generation(id)?.coverage == .unknown)

        // Rereading from 1 when only 5 onwards is retained: everything up to 9 is stored.
        _ = try await repository.commit(page([record(9)], oldest: 5, beforeRetained: true), requestedAfter: 1, generation: id, at: start)
        #expect(try await repository.generation(id)?.coverage == .unknown)

        _ = try await repository.commit(page([record(20)], oldest: 20, beforeRetained: true), requestedAfter: 9, generation: id, at: start)
        let generation = try #require(try await repository.generation(id))
        #expect(generation.coverage == .possibleGap)
        #expect(generation.lastObservedBounds == HistoryBounds(oldestEventID: 20, newestEventID: 100, resetID: nil))
    }

    @Test func warnsAboutAPossibleGapWhenRereadingFromTheBeginning() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        _ = try await repository.commit(page([record(1), record(9)]), requestedAfter: 0, generation: id, at: start)
        _ = try await repository.commit(page([record(20)], oldest: 20), requestedAfter: 0, generation: id, at: start)
        #expect(try await repository.generation(id)?.coverage == .possibleGap)
    }

    @Test func remembersThatTheDeviceWasSeenEmpty() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let id = try await addProfile(to: repository).currentGenerationID
        #expect(try await repository.generation(id)?.lastObservedBounds == nil)
        _ = try await repository.commit(page([], next: 0, oldest: nil, newest: nil), requestedAfter: 0, generation: id, at: start)
        #expect(try await repository.generation(id)?.lastObservedBounds == HistoryBounds(oldestEventID: nil, newestEventID: nil, resetID: nil))
    }

    // MARK: Profiles and generations

    @Test func profilesDoNotShareEventsOrCursors() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let real = try await addProfile(to: repository)
        let demo = try await addProfile(to: repository, source: .demo)
        _ = try await repository.commit(page([record(1)]), requestedAfter: 0, generation: real.currentGenerationID, at: start)
        _ = try await repository.commit(page([record(1, duration: 7), record(2)]), requestedAfter: 0, generation: demo.currentGenerationID, at: start)

        let realEvents = try await repository.events(generation: real.currentGenerationID)
        let demoEvents = try await repository.events(generation: demo.currentGenerationID)
        #expect(realEvents.map(\.record) == [record(1)])
        #expect(demoEvents.map(\.record) == [record(1, duration: 7), record(2)])
        #expect(demoEvents.allSatisfy { $0.source == .demo && $0.deviceID == demo.id })
        #expect(try await repository.generation(real.currentGenerationID)?.lastCommittedCursor == 1)
    }

    @Test func aNewGenerationArchivesThePreviousOneAndReusesIDs() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let profile = try await addProfile(to: repository)
        let old = profile.currentGenerationID
        _ = try await repository.commit(page([record(1)]), requestedAfter: 0, generation: old, at: start)

        let new = DeviceGeneration(id: UUID(), deviceID: profile.id, createdAt: later)
        try await repository.startGeneration(new)
        #expect(try await repository.profile(profile.id)?.currentGenerationID == new.id)
        #expect(try await repository.generation(old)?.archivedAt == later)

        _ = try await repository.commit(page([record(1, duration: 7)]), requestedAfter: 0, generation: new.id, at: later)
        #expect(try await repository.events(generation: old).map(\.record) == [record(1)])
        #expect(try await repository.events(generation: new.id).map(\.record) == [record(1, duration: 7)])
        await #expect(throws: RepositoryError.generationArchived) {
            try await repository.commit(page([record(2)]), requestedAfter: 1, generation: old, at: later)
        }
    }

    @Test func persistsProfileChangesAndThePendingRefresh() async throws {
        try await withTemporaryStore { url in
            let repository = try SwiftDataEventRepository(url: url)
            var profile = try await addProfile(to: repository)
            guard case .info(let info) = try DeviceMessage(jsonLine: Data(SampleCapture.info.utf8)) else {
                Issue.record("not info"); return
            }
            profile.displayName = "Renamed"
            profile.lastObservedInfo = info
            profile.lastSuccessfulSyncAt = later
            try await repository.update(profile)
            try await repository.setNeedsHistoryRefresh(true, generation: profile.currentGenerationID)

            let reopened = try SwiftDataEventRepository(url: url)
            #expect(try await reopened.profile(profile.id) == profile)
            #expect(try await reopened.generation(profile.currentGenerationID)?.needsHistoryRefresh == true)
        }
    }

    @Test func rejectsInvalidProfileOperations() async throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let profile = try await addProfile(to: repository)
        let generation = try #require(try await repository.generation(profile.currentGenerationID))
        await #expect(throws: RepositoryError.alreadyExists) { try await repository.create(profile, with: generation) }
        await #expect(throws: RepositoryError.generationMismatch) {
            try await repository.create(profile, with: DeviceGeneration(id: UUID(), deviceID: UUID(), createdAt: start))
        }
        await #expect(throws: RepositoryError.generationNotFound) {
            try await repository.commit(page([record(1)]), requestedAfter: 0, generation: UUID(), at: start)
        }
    }

    // MARK: Migration

    @Test func opensADatabaseOfTheFirstVersion() async throws {
        try await withTemporaryStore { url in
            let deviceID = UUID()
            let generation = DeviceGeneration(id: UUID(), deviceID: deviceID, createdAt: start, lastCommittedCursor: 1)
            let profile = DeviceProfile(
                id: deviceID, displayName: "Old", source: .hardware, currentGenerationID: generation.id, createdAt: start
            )
            let event = PuffEvent(
                deviceID: deviceID, generationID: generation.id, record: record(1), source: .device,
                importedAt: start, lastUpdatedAt: start
            )
            do {
                let schema = Schema(versionedSchema: SchemaV1.self)
                let context = ModelContext(try ModelContainer(
                    for: schema, configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                ))
                context.insert(try StoredProfile(profile))
                context.insert(StoredGeneration(generation))
                context.insert(StoredEvent(event))
                try context.save()
            }
            let repository = try SwiftDataEventRepository(url: url)
            #expect(try await repository.profiles() == [profile])
            #expect(try await repository.generation(generation.id) == generation)
            #expect(try await repository.events(generation: generation.id) == [event])
            #expect(try await repository.snapshots(device: deviceID) == DeviceSnapshots())
        }
    }
}
