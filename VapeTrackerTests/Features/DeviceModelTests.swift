import Foundation
import Testing
@testable import VapeTracker

@MainActor
struct DeviceModelTests {
    private let repository: SwiftDataEventRepository
    private let dependencies: AppDependencies
    private let transports = TransportLog()

    init() throws {
        let repository = try SwiftDataEventRepository(url: nil)
        let transports = transports
        self.repository = repository
        dependencies = AppDependencies(
            repository: repository,
            makeTransport: { profile, configuration in
                var accessory = transports.accessory
                if let configuration { accessory.sessionGapMs = configuration.sessionGapMs }
                let transport = DemoTransport(accessory: accessory, now: { SimulatedAccessory.sampleNow })
                transports.append(transport)
                return transport
            },
            now: { SimulatedAccessory.sampleNow },
            calendar: { Calendar(identifier: .gregorian) },
            makeID: { UUID() },
            exportDirectory: .temporaryDirectory.appending(path: UUID().uuidString)
        )
    }

    private func startedModel() async -> DeviceModel {
        let model = DeviceModel(dependencies: dependencies)
        await model.load()
        await model.startDemo()
        await model.waitUntilIdle()
        return model
    }

    @Test func remembersTheSessionGapAfterRelaunching() async throws {
        let model = await startedModel()
        model.setSessionGap(milliseconds: 90_000)
        await model.waitUntilIdle()
        guard case .configured(let configuration) = model.status else { return #expect(Bool(false), "\(model.status)") }
        #expect(configuration.sessionGapMs == 90_000)

        let relaunched = DeviceModel(dependencies: dependencies)
        await relaunched.load()
        await relaunched.syncAndWait()
        #expect(relaunched.snapshots.configuration?.configuration.sessionGapMs == 90_000)
    }

    @Test func aRejectedSessionGapIsNotShownAsConfirmed() async {
        let model = await startedModel()
        model.setSessionGap(milliseconds: 1000)
        await model.waitUntilIdle()
        guard case .failed = model.status else { return #expect(Bool(false), "\(model.status)") }
        #expect(model.snapshots.configuration?.configuration.sessionGapMs == 300_000)
    }

    @Test func rereadingAddsNothing() async {
        let model = await startedModel()
        model.sync(rereadsHistory: true)
        await model.waitUntilIdle()
        #expect(model.status == .finished(SyncReport()))
        #expect(model.storedEventCount == 9)
        #expect(await transports.commands().filter { $0.hasPrefix("API EVENTS 0 ") }.count == 2)
    }

    @Test func renames() async {
        let model = await startedModel()
        await model.rename(to: "  Living room ")
        #expect(model.profile?.displayName == "Living room")
        await model.rename(to: "   ")
        #expect(model.profile?.displayName == "Living room")
        #expect(model.profile?.lastSuccessfulSyncAt != nil)
    }

    @Test func deletesOnlyFromThePhone() async throws {
        let model = await startedModel()
        let profile = try #require(model.profile), generationID = profile.currentGenerationID
        let export = try await model.exportService.export(profile, period: .all, filter: .both, quality: nil)
        let commands = await transports.commands()

        await model.delete(profile)
        #expect(model.profile == nil && model.storedEventCount == 0 && model.generation == nil)
        #expect(try await repository.eventCount(generation: generationID) == 0)
        #expect(try await repository.generation(generationID) == nil)
        #expect(try await repository.snapshots(device: profile.id) == DeviceSnapshots())
        #expect(!FileManager.default.fileExists(atPath: export.url.path))
        #expect(await transports.commands() == commands)

        await model.startDemo()
        await model.waitUntilIdle()
        #expect(model.storedEventCount == 9)
        #expect(await !transports.commands().contains { $0.uppercased().contains("RESET") })
    }

    @Test func deletingDuringASyncLeavesNothing() async throws {
        let model = await startedModel()
        let profile = try #require(model.profile)
        model.sync(rereadsHistory: true)
        await model.delete(profile)
        #expect(model.profile == nil && !model.isSyncing && model.status == .idle)
        #expect(try await repository.eventCount(device: profile.id) == 0)
    }

    @Test func archivesAndRestores() async throws {
        let model = await startedModel()
        let first = try #require(model.profile)
        await model.archive()
        #expect(model.profile == nil && model.archivedProfiles.map(\.id) == [first.id])
        await model.startDemo()
        await model.waitUntilIdle()
        let second = try #require(model.profile)

        await model.restore(try #require(model.archivedProfiles.first))
        #expect(model.profile?.id == first.id && model.storedEventCount == 9)
        #expect(model.archivedProfiles.map(\.id) == [second.id])
        await model.delete(second)
        #expect(model.profile?.id == first.id && model.storedEventCount == 9 && model.archivedProfiles.isEmpty)
    }

    @Test func startsANewHistoryAfterTheMemoryIsReplaced() async throws {
        let model = await startedModel()
        #expect(!model.canStartNewHistory)
        await transports.last?.operate { accessory in
            accessory = SimulatedAccessory(poweredOnAtMs: 1_741_601_000_000)
            accessory.recordPuff(atMs: 1_741_601_100_000, durationMs: 1000, by: .personal)
        }
        // The next connection finds the replaced memory too.
        await transports.replaceAccessoryWithLast()
        await model.syncAndWait()
        #expect(model.status == .failed(.identityConflict(.cursorAhead)))
        #expect(model.canStartNewHistory && model.storedEventCount == 9)

        await model.startNewHistory()
        await model.waitUntilIdle()
        #expect(model.storedEventCount == 10 && !model.canStartNewHistory)
        #expect(model.generation?.coverage == .observed)
    }
}

/// Every simulated connection made during a test.
private final class TransportLog: @unchecked Sendable {
    private let lock = NSLock()
    private var transports: [DemoTransport] = []
    private var current = SimulatedAccessory.sample()

    var accessory: SimulatedAccessory { lock.withLock { current } }
    var last: DemoTransport? { lock.withLock { transports.last } }

    func append(_ transport: DemoTransport) {
        lock.withLock { transports.append(transport) }
    }

    func replaceAccessoryWithLast() async {
        guard let accessory = await last?.accessory else { return }
        lock.withLock { current = accessory }
    }

    func commands() async -> [String] {
        var commands: [String] = []
        for transport in lock.withLock({ transports }) { commands += await transport.commands }
        return commands
    }
}
