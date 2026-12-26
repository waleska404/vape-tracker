import Foundation
import Observation

/// The current accessory and its synchronization, shared by all tabs so that only one sync
/// can run.
@MainActor
@Observable
final class DeviceModel {
    enum Status: Equatable {
        case idle
        case syncing(SyncPhase)
        case finished(SyncReport)
        case failed(SyncFailure)
    }

    private(set) var isLoaded = false
    private(set) var profile: DeviceProfile?
    private(set) var generation: DeviceGeneration?
    private(set) var storedEventCount = 0
    private(set) var status = Status.idle
    /// Changes whenever stored data may have changed.
    private(set) var revision = 0

    private let dependencies: AppDependencies
    private var coordinator: SyncCoordinator?
    private var syncTask: Task<Void, Never>?

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    var isSyncing: Bool { syncTask != nil }

    func load() async {
        do {
            profile = try await dependencies.repository.profiles().first { $0.source == .demo }
            if let profile {
                generation = try await dependencies.repository.generation(profile.currentGenerationID)
                storedEventCount = try await dependencies.repository.eventCount(generation: profile.currentGenerationID)
            }
        } catch {
            status = .failed(.storage)
        }
        isLoaded = true
        revision += 1
    }

    func startDemo() async {
        guard profile == nil else { return }
        let deviceID = dependencies.makeID()
        let date = dependencies.now()
        let generation = DeviceGeneration(id: dependencies.makeID(), deviceID: deviceID, createdAt: date)
        let profile = DeviceProfile(
            id: deviceID, displayName: String(localized: "Demo accessory"), source: .demo,
            currentGenerationID: generation.id, createdAt: date
        )
        do {
            try await dependencies.repository.create(profile, with: generation)
        } catch {
            status = .failed(.storage)
            return
        }
        await load()
        sync()
    }

    func sync() {
        guard syncTask == nil, let profile, let coordinator = coordinator(for: profile) else { return }
        status = .syncing(.connecting)
        syncTask = Task {
            let result: Status
            do throws(SyncFailure) {
                result = .finished(try await coordinator.sync { phase in
                    await self.show(phase)
                })
            } catch {
                result = error == .cancelled ? .idle : .failed(error)
            }
            await load()
            status = result
            syncTask = nil
        }
    }

    /// Joins the running sync if there is one.
    func syncAndWait() async {
        sync()
        await syncTask?.value
    }

    func cancel() {
        syncTask?.cancel()
    }

    private func show(_ phase: SyncPhase) {
        status = .syncing(phase)
    }

    private func coordinator(for profile: DeviceProfile) -> SyncCoordinator? {
        if let coordinator { return coordinator }
        guard let transport = dependencies.makeTransport(profile) else { return nil }
        coordinator = SyncCoordinator(
            deviceID: profile.id,
            client: ProtocolClient(transport: transport),
            repository: dependencies.repository,
            now: dependencies.now
        )
        return coordinator
    }
}
