import Foundation
import Testing
@testable import VapeTracker

@Suite(.timeLimit(.minutes(1)))
struct SyncCoordinatorTests {
    // MARK: Downloading

    @Test func downloadsNineEventsInTwoPagesAndNeverTwice() async throws {
        let environment = try await SyncEnvironment()
        let log = PhaseLog()
        let first = try await environment.coordinator.sync { await log.append($0) }
        #expect(first == SyncReport(insertedCount: 9))
        #expect(await environment.transport.commands == [
            "API INFO", "API CLOCK", "API SYNC 1741601400",
            "API EVENTS 0 5", "API ACK 6", "API EVENTS 6 5", "API ACK 11", "API STATS", "API CONFIG",
        ])
        #expect(await log.phases == [
            .connecting, .identifying, .checkingClock, .synchronizingClock,
            .downloading(received: 0, expected: 9), .downloading(received: 5, expected: 9), .finishing,
        ])

        let records = try await environment.records
        #expect(records.map(\.eventID) == [2, 3, 4, 5, 6, 8, 9, 10, 11])
        #expect(records.filter { $0.userMode == .personal }.map(\.durationMs).reduce(0, +) == 8250)

        let generation = try await environment.generation
        #expect(generation.lastCommittedCursor == 11)
        #expect(!generation.needsHistoryRefresh)
        #expect(generation.coverage == .observed)
        let snapshots = try await environment.repository.snapshots(device: environment.deviceID)
        #expect(snapshots.stats?.stats.personalCount == 5 && snapshots.stats?.bootID == 4)
        #expect(snapshots.configuration?.configuration.sessionGapMs == 300_000)
        let profile = try await environment.repository.profile(environment.deviceID)
        #expect(profile?.lastSuccessfulSyncAt == SimulatedAccessory.sampleNow)
        #expect(profile?.lastObservedInfo?.board == "ARDUINO_MEGA_2560")

        // The clock is set now, so only what is new is requested.
        #expect(try await environment.coordinator.sync() == SyncReport())
        #expect(try await environment.coordinator.sync(rereadsHistory: true) == SyncReport())
        #expect(try await environment.records == records)
        #expect(await environment.commandCount("API SYNC") == 1)
        #expect(await environment.commandCount("API EVENTS 0") == 2)
    }

    @Test func downloadsOnlyWhatIsNew() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        await environment.transport.operate {
            $0.recordPuff(atMs: 1_741_601_500_000, durationMs: 1000, by: .personal)
        }
        #expect(try await environment.coordinator.sync() == SyncReport(insertedCount: 1))
        #expect(try await environment.records.last?.time == .synced(epochMs: 1_741_601_499_745))
        #expect(try await environment.generation.lastCommittedCursor == 13)
    }

    @Test func handlesAnEmptyAccessory() async throws {
        let environment = try await SyncEnvironment(accessory: SimulatedAccessory(poweredOnAtMs: 1_741_601_000_000))
        #expect(try await environment.coordinator.sync() == SyncReport())
        #expect(try await environment.generation.coverage == .observed)
    }

    @Test func finishesALongHistoryInOneSync() async throws {
        var accessory = SimulatedAccessory(poweredOnAtMs: 1_741_500_000_000, slotCount: 200)
        for index: Int64 in 0..<150 {
            accessory.recordPuff(atMs: 1_741_500_010_000 + index * 10_000, durationMs: 1000, by: .personal)
        }
        let environment = try await SyncEnvironment(accessory: accessory)
        #expect(try await environment.coordinator.sync() == SyncReport(insertedCount: 150))
        #expect(try await !environment.generation.needsHistoryRefresh)
    }

    // MARK: Clock

    @Test func settingTheClockDatesEventsAlreadyStored() async throws {
        var accessory = SimulatedAccessory.sample()
        accessory.recordPuff(atMs: 1_741_601_350_000, durationMs: 1000, by: .personal)
        // The clock cannot be set the first time, so the event arrives with no date.
        let environment = try await SyncEnvironment(accessory: accessory)
        let page = try await {
            let client = ProtocolClient(transport: environment.transport)
            try await client.connect()
            let page = try await client.events(after: 0, limit: 5)
            let last = try await client.events(after: 6, limit: 5)
            await client.disconnect()
            return (page, last)
        }()
        for (after, page) in [(Int64(0), page.0), (6, page.1)] {
            _ = try await environment.repository.commit(
                page, requestedAfter: after, generation: environment.generationID, at: .distantPast
            )
        }
        #expect(try await environment.records.last?.time == .unknown)

        #expect(try await environment.coordinator.sync() == SyncReport(enrichedCount: 1))
        let records = try await environment.records
        #expect(records.last?.time == .backfilled(epochMs: 1_741_601_349_745))
        #expect(records.filter { $0.bootID == 2 }.allSatisfy { $0.time == .unknown })
        #expect(try await environment.generation.lastCommittedCursor == 12)
    }

    @Test func correctsOnlyALargeDrift() async throws {
        for (drift, expectedSyncs) in [(20.0, 1), (40.0, 2), (-40.0, 2)] {
            let environment = try await SyncEnvironment()
            _ = try await environment.coordinator.sync()
            let now = SimulatedAccessory.sampleNow
            await environment.transport.operate { accessory in
                accessory.synchronizeClock(epochSeconds: Int64(now.timeIntervalSince1970 + drift))
            }
            _ = try await environment.coordinator.sync()
            #expect(await environment.commandCount("API SYNC") == expectedSyncs, "drift \(drift)")
        }
    }

    @Test func aLostSyncAnswerDoesNotWriteAnotherAnchor() async throws {
        let environment = try await SyncEnvironment(
            faults: [.init(command: "API SYNC", effect: .loseAnswer)], timeout: .milliseconds(300)
        )
        #expect(try await environment.coordinator.sync() == SyncReport(insertedCount: 9))
        #expect(await environment.commandCount("API SYNC") == 1)
        #expect(await environment.commandCount("API CLOCK") == 2)
        #expect(try await !environment.generation.needsHistoryRefresh)
    }

    @Test func aLostSyncCommandIsSentAgain() async throws {
        let environment = try await SyncEnvironment(
            faults: [.init(command: "API SYNC", effect: .loseCommand)], timeout: .milliseconds(300)
        )
        #expect(try await environment.coordinator.sync() == SyncReport(insertedCount: 9))
        #expect(await environment.commandCount("API SYNC") == 2)
    }

    @Test func readsWithoutDatesWhenThePhoneClockIsInvalid() async throws {
        let environment = try await SyncEnvironment(now: Date(timeIntervalSince1970: 1000))
        #expect(try await environment.coordinator.sync() == SyncReport(insertedCount: 9, isClockUnsynced: true))
        #expect(await environment.commandCount("API SYNC") == 0)
    }

    @Test func anInterruptedRereadStartsOver() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        for _ in 0..<4 {
            await environment.transport.inject(.init(command: "API EVENTS 6", effect: .disconnect(atLine: 1)))
        }
        await #expect(throws: SyncFailure.connectionLost) {
            try await environment.coordinator.sync(rereadsHistory: true)
        }
        #expect(try await environment.generation.needsHistoryRefresh)
        #expect(try await environment.generation.lastCommittedCursor == 11)

        #expect(try await environment.coordinator.sync() == SyncReport())
        #expect(await environment.transport.commands.suffix(6).first == "API EVENTS 0 5")
        #expect(try await !environment.generation.needsHistoryRefresh)
    }

    // MARK: Failures

    @Test(arguments: [
        DemoTransport.Fault(command: "API EVENTS 6", effect: .disconnect(atLine: 2)),
        .init(command: "API EVENTS 6", effect: .corrupt(line: 1)),
        .init(command: "API EVENTS 0", effect: .corrupt(line: 5)),
        .init(command: "API ACK 6", effect: .disconnect(atLine: 0)),
        .init(command: "API STATS", effect: .disconnect(atLine: 0)),
        .init(command: "API INFO", effect: .corrupt(line: 0)),
    ])
    func recoversFromOneFailure(fault: DemoTransport.Fault) async throws {
        let environment = try await SyncEnvironment(faults: [fault])
        let report = try await environment.coordinator.sync()
        #expect(report.insertedCount == 9)
        #expect(try await environment.records.count == 9)
        #expect(await environment.transport.connectionCount == 2)
    }

    @Test func givesUpAfterThreeRetriesKeepingWhatItHas() async throws {
        let cut = DemoTransport.Fault(command: "API EVENTS 6", effect: .disconnect(atLine: 1))
        let environment = try await SyncEnvironment(faults: Array(repeating: cut, count: 4))
        await #expect(throws: SyncFailure.connectionLost) { try await environment.coordinator.sync() }
        #expect(await environment.transport.connectionCount == 4)
        #expect(try await environment.records.map(\.eventID) == [2, 3, 4, 5, 6])
        #expect(try await environment.generation.lastCommittedCursor == 6)
        #expect(try await environment.generation.coverage == .unknown)

        #expect(try await environment.coordinator.sync().insertedCount == 4)
    }

    @Test func retriesARefusedConnection() async throws {
        let environment = try await SyncEnvironment(refusedConnections: 1)
        #expect(try await environment.coordinator.sync().insertedCount == 9)
        let unreachable = try await SyncEnvironment(refusedConnections: 9)
        await #expect(throws: SyncFailure.connectionLost) { try await unreachable.coordinator.sync() }
    }

    @Test func waitsWhileBusyWithoutReconnecting() async throws {
        let busy = DemoTransport.Fault(command: "API EVENTS 6", effect: .busy)
        let environment = try await SyncEnvironment(faults: Array(repeating: busy, count: 3))
        let log = PhaseLog()
        #expect(try await environment.coordinator.sync { await log.append($0) }.insertedCount == 9)
        #expect(await log.phases.filter { $0 == .waitingBusy }.count == 3)
        #expect(await environment.transport.connectionCount == 1)
    }

    @Test func reportsAnAccessoryThatStaysBusy() async throws {
        var accessory = SimulatedAccessory.sample()
        accessory.isDetecting = true
        let environment = try await SyncEnvironment(accessory: accessory)
        await #expect(throws: SyncFailure.deviceBusy) { try await environment.coordinator.sync() }
        #expect(await environment.commandCount("API INFO") == 4)
    }

    @Test func cancellingAfterAPageKeepsIt() async throws {
        let environment = try await SyncEnvironment()
        let gate = PhaseLog()
        let task = Task {
            try await environment.coordinator.sync { phase in
                await gate.append(phase)
                if case .downloading(received: 5, _) = phase { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: SyncFailure.cancelled) { try await task.value }
        #expect(try await environment.generation.lastCommittedCursor == 6)
        #expect(try await environment.records.count == 5)
        #expect(try await environment.coordinator.sync().insertedCount == 4)
    }

    @Test func runsOnceAtATime() async throws {
        let environment = try await SyncEnvironment()
        let coordinator = environment.coordinator
        _ = try await coordinator.sync { phase in
            guard phase == .finishing else { return }
            await #expect(throws: SyncFailure.alreadyRunning) { try await coordinator.sync() }
        }
    }

    @Test func storageFailuresDoNotAcknowledge() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.store")
        let environment = try await SyncEnvironment(repository: SwiftDataEventRepository(url: url))
        let readOnly = SyncCoordinator(
            deviceID: environment.deviceID, client: ProtocolClient(transport: environment.transport),
            repository: try SwiftDataEventRepository(url: url, allowsSave: false),
            now: { SimulatedAccessory.sampleNow }, clock: InstantClock()
        )
        await #expect(throws: SyncFailure.storage) { try await readOnly.sync() }
        #expect(await environment.commandCount("API ACK") == 0)
    }

    // MARK: Identity, resets and rotation

    @Test func stopsWhenTheAccessoryHasFewerRecords() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let records = try await environment.records
        await environment.transport.operate { $0 = SimulatedAccessory(poweredOnAtMs: 1_741_601_000_000) }

        await #expect(throws: SyncFailure.identityConflict(.cursorAhead)) { try await environment.coordinator.sync() }
        #expect(try await environment.records == records)
        #expect(try await environment.generation.coverage == .identityConflict)
        #expect(await environment.commandCount("API EVENTS") == 2)

        // The right accessory comes back.
        await environment.transport.operate { $0 = .sample() }
        _ = try await environment.coordinator.sync()
        #expect(try await environment.generation.coverage == .possibleGap)
    }

    @Test func stopsWhenAKnownEventIsDifferent() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        let records = try await environment.records
        await environment.transport.operate { accessory in
            accessory = SimulatedAccessory(poweredOnAtMs: 1_741_600_000_000)
            for index: Int64 in 1...20 {
                accessory.recordPuff(atMs: 1_741_600_000_000 + index * 10_000, durationMs: 777, by: .personal)
            }
        }
        // Its clock is unset, so history is read from the beginning and does not match.
        await #expect(throws: SyncFailure.identityConflict(.differentEvent)) {
            try await environment.coordinator.sync()
        }
        #expect(try await environment.records == records)
        #expect(try await environment.generation.lastCommittedCursor == 11)
    }

    @Test func refusesAnotherHardwareID() async throws {
        let environment = try await SyncEnvironment(hardwareID: "A")
        await #expect(throws: SyncFailure.identityConflict(.differentHardware)) {
            try await environment.coordinator.sync()
        }
        #expect(try await environment.records.isEmpty)
    }

    @Test func aResetKeepsTheLocalHistory() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        await environment.transport.operate {
            $0.recordPuff(atMs: 1_741_601_500_000, durationMs: 1000, by: .personal)
            $0.resetHistory()
            $0.recordPuff(atMs: 1_741_601_600_000, durationMs: 1000, by: .guest)
        }
        #expect(try await environment.coordinator.sync() == SyncReport(insertedCount: 1))
        #expect(try await environment.records.count == 10)
        let generation = try await environment.generation
        #expect(generation.lastObservedBounds?.resetID == 14)
        #expect(generation.coverage == .possibleGap) // The event before the reset was never read.
    }

    @Test func aResetDuringTheDownloadIsNoted() async throws {
        let environment = try await SyncEnvironment()
        let log = PhaseLog()
        _ = try await environment.coordinator.sync { phase in
            guard case .downloading(received: 5, _) = phase, await !log.phases.contains(phase) else { return }
            await log.append(phase)
            await environment.transport.operate { $0.resetHistory() }
        }
        #expect(try await environment.records.map(\.eventID) == [2, 3, 4, 5, 6])
        #expect(await environment.commandCount("API INFO") == 2)
        #expect(try await environment.generation.lastObservedBounds?.resetID == 13)
        #expect(try await environment.generation.coverage == .possibleGap)
    }

    @Test func rotationWarnsAboutUnreadEventsAndKeepsStoredOnes() async throws {
        let environment = try await SyncEnvironment(accessory: .sample(slotCount: 20))
        _ = try await environment.coordinator.sync()
        await environment.transport.operate { accessory in
            for index: Int64 in 1...30 {
                accessory.recordPuff(atMs: 1_741_601_500_000 + index * 10_000, durationMs: 1000, by: .personal)
            }
        }
        // 20 slots, one of them taken by the clock anchor this sync writes.
        #expect(try await environment.coordinator.sync().insertedCount == 19)
        #expect(try await environment.records.count == 28)
        #expect(try await environment.generation.coverage == .possibleGap)
    }

    @Test func rebootsAreNotNewGenerations() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        await environment.transport.operate { $0.reboot(atMs: 1_741_601_500_000) }
        #expect(try await environment.coordinator.sync() == SyncReport())
        #expect(await environment.commandCount("API SYNC") == 2)
        #expect(try await environment.generation.coverage == .observed)
    }

    // MARK: Configuration

    @Test func savesTheConfirmedSessionGap() async throws {
        let environment = try await SyncEnvironment()
        #expect(try await environment.coordinator.setSessionGap(milliseconds: 600_000).sessionGapMs == 600_000)
        await environment.transport.operate { $0.reboot(atMs: 1_741_601_500_000) }
        _ = try await environment.coordinator.sync()
        let snapshots = try await environment.repository.snapshots(device: environment.deviceID)
        #expect(snapshots.configuration?.configuration.sessionGapMs == 600_000)
    }

    @Test func aLostSessionGapAnswerIsCheckedBeforeResending() async throws {
        let environment = try await SyncEnvironment(
            faults: [.init(command: "API SET", effect: .loseAnswer)], timeout: .milliseconds(300)
        )
        #expect(try await environment.coordinator.setSessionGap(milliseconds: 600_000).sessionGapMs == 600_000)
        #expect(await environment.commandCount("API SET") == 1)
    }

    @Test func aRejectedSessionGapChangesNothing() async throws {
        let environment = try await SyncEnvironment()
        _ = try await environment.coordinator.sync()
        await #expect(throws: SyncFailure.device(.invalidArgument)) {
            try await environment.coordinator.setSessionGap(milliseconds: 1000)
        }
        let snapshots = try await environment.repository.snapshots(device: environment.deviceID)
        #expect(snapshots.configuration?.configuration.sessionGapMs == 300_000)
    }

    // MARK: Demo

    @Test func theDemoSynchronizesAndSurvivesARelaunch() async throws {
        let created = Date(timeIntervalSince1970: 1_741_620_000)
        let environment = try await SyncEnvironment(accessory: .demo(endingAt: created), now: created)
        let first = try await environment.coordinator.sync()
        #expect(first.insertedCount > 25 && !first.hasMore)

        // Relaunched the next day: the accessory is rebuilt from the same date.
        let tomorrow = created.addingTimeInterval(86_400)
        let relaunched = SyncCoordinator(
            deviceID: environment.deviceID,
            client: ProtocolClient(transport: DemoTransport(accessory: .demo(endingAt: created), now: { tomorrow })),
            repository: environment.repository, now: { tomorrow }, clock: InstantClock()
        )
        #expect(try await relaunched.sync() == SyncReport())
    }
}
