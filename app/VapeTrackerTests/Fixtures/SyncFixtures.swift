import Foundation
@testable import VapeTracker

extension SimulatedAccessory {
    static let sampleNow = Date(timeIntervalSince1970: 1_741_601_400.255)

    /// The accessory `SampleCapture` was read from, just powered on for the fourth time.
    static func sample(slotCount: Int = 99) -> SimulatedAccessory {
        let secondBoot: Int64 = 1_741_590_000_000
        let thirdBoot: Int64 = 1_741_600_700_125
        var accessory = SimulatedAccessory(poweredOnAtMs: 1_741_580_000_000, slotCount: slotCount)
        accessory.synchronizeClock(epochSeconds: 1_741_580_000)
        accessory.reboot(atMs: secondBoot)
        accessory.recordPuff(atMs: secondBoot + 20_000, durationMs: 1500, by: .personal)
        accessory.recordPuff(atMs: secondBoot + 30_250, durationMs: 2100, by: .personal)
        accessory.recordPuff(atMs: secondBoot + 45_000, durationMs: 900, by: .personal)
        accessory.recordPuff(atMs: secondBoot + 70_000, durationMs: 3000, by: .guest)
        accessory.recordPuff(atMs: secondBoot + 82_000, durationMs: 2500, by: .guest)
        accessory.reboot(atMs: thirdBoot)
        accessory.advance(toMs: thirdBoot + 875)
        accessory.synchronizeClock(epochSeconds: 1_741_600_701)
        accessory.recordPuff(atMs: thirdBoot + 100_000, durationMs: 2000, by: .personal)
        accessory.recordPuff(atMs: thirdBoot + 115_500, durationMs: 1750, by: .personal)
        accessory.recordPuff(atMs: thirdBoot + 145_020, durationMs: 1600, by: .guest)
        accessory.recordPuff(atMs: thirdBoot + 152_003, durationMs: 2250, by: .guest)
        accessory.reboot(atMs: 1_741_601_300_000)
        return accessory
    }
}

/// Makes every wait instantaneous, so retry delays do not slow the tests down.
struct InstantClock: Clock {
    typealias Instant = ContinuousClock.Instant
    var now: Instant { ContinuousClock().now }
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        await Task.yield()
    }
}

/// A profile, its database and a coordinator connected to a simulated accessory.
struct SyncEnvironment {
    let repository: SwiftDataEventRepository
    let transport: DemoTransport
    let coordinator: SyncCoordinator
    let deviceID: UUID
    let generationID: UUID

    init(
        accessory: SimulatedAccessory = .sample(),
        now: Date = SimulatedAccessory.sampleNow,
        faults: [DemoTransport.Fault] = [],
        refusedConnections: Int = 0,
        timeout: Duration = .seconds(5),
        repository: SwiftDataEventRepository? = nil,
        hardwareID: String? = nil
    ) async throws {
        let repository = try repository ?? SwiftDataEventRepository(url: nil)
        let deviceID = UUID()
        let generation = DeviceGeneration(id: UUID(), deviceID: deviceID, createdAt: now)
        var profile = DeviceProfile(
            id: deviceID, displayName: "Test", source: .demo, currentGenerationID: generation.id, createdAt: now
        )
        profile.hardwareID = hardwareID
        try await repository.create(profile, with: generation)
        self.repository = repository
        self.deviceID = deviceID
        generationID = generation.id
        transport = DemoTransport(
            accessory: accessory, now: { now }, faults: faults, refusedConnections: refusedConnections
        )
        coordinator = SyncCoordinator(
            deviceID: deviceID,
            client: ProtocolClient(transport: transport, timeouts: .init(single: timeout, page: timeout)),
            repository: repository, now: { now }, clock: InstantClock(), jitter: { 0 }
        )
    }

    var generation: DeviceGeneration {
        get async throws { try await repository.generation(generationID)! }
    }

    var records: [PuffRecord] {
        get async throws { try await repository.events(generation: generationID).map(\.record) }
    }

    func commandCount(_ prefix: String) async -> Int {
        await transport.commands.filter { $0.hasPrefix(prefix) }.count
    }
}

actor PhaseLog {
    private(set) var phases: [SyncPhase] = []
    func append(_ phase: SyncPhase) { phases.append(phase) }
}
