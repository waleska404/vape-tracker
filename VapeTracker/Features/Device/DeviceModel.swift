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
        /// The accessory confirmed this configuration.
        case configured(DeviceConfiguration)
        case failed(SyncFailure)
    }

    private(set) var isLoaded = false
    private(set) var profile: DeviceProfile?
    private(set) var archivedProfiles: [DeviceProfile] = []
    private(set) var generation: DeviceGeneration?
    private(set) var snapshots = DeviceSnapshots()
    private(set) var storedEventCount = 0
    private(set) var status = Status.idle
    /// Changes whenever stored data may have changed.
    private(set) var revision = 0

    let exportService: ExportService
    private let dependencies: AppDependencies
    private var coordinator: SyncCoordinator?
    private var syncTask: Task<Void, Never>?

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        exportService = dependencies.exportService
    }

    var isSyncing: Bool { syncTask != nil }

    /// The connected accessory's records do not continue the stored ones, and keeping both
    /// apart would solve it. Different hardware needs its own profile instead.
    var canStartNewHistory: Bool {
        guard case .failed(.identityConflict(let conflict)) = status else { return false }
        return conflict != .differentHardware
    }

    func load() async {
        do {
            let profiles = try await dependencies.repository.profiles()
            let current = profiles.first { $0.archivedAt == nil }
            if let current {
                generation = try await dependencies.repository.generation(current.currentGenerationID)
                snapshots = try await dependencies.repository.snapshots(device: current.id)
                storedEventCount = try await dependencies.repository.eventCount(device: current.id)
            } else {
                generation = nil
                snapshots = DeviceSnapshots()
                storedEventCount = 0
            }
            profile = current
            archivedProfiles = profiles.filter { $0.archivedAt != nil }
        } catch {
            status = .failed(.storage)
        }
        isLoaded = true
        revision += 1
    }

    // MARK: Profiles

    func startDemo() async {
        guard profile == nil else { return }
        let deviceID = dependencies.makeID()
        let date = dependencies.now()
        let generation = DeviceGeneration(id: dependencies.makeID(), deviceID: deviceID, createdAt: date)
        let profile = DeviceProfile(
            id: deviceID, displayName: String(localized: "Demo accessory"), source: .demo,
            currentGenerationID: generation.id, createdAt: date
        )
        let isCreated = await change { try await $0.create(profile, with: generation) }
        if isCreated { sync() }
    }

    func rename(to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let profile, !name.isEmpty else { return }
        await change { try await $0.modify(profile.id) { $0.displayName = name } }
    }

    /// Puts the current profile aside, keeping its data.
    func archive() async {
        guard let profile else { return }
        let date = dependencies.now()
        await change { try await $0.modify(profile.id) { $0.archivedAt = date } }
    }

    /// Makes an archived profile the current one. The current one, if any, is archived.
    func restore(_ archived: DeviceProfile) async {
        let current = profile
        let date = dependencies.now()
        await change { repository in
            if let current { try await repository.modify(current.id) { $0.archivedAt = date } }
            try await repository.modify(archived.id) { $0.archivedAt = nil }
        }
    }

    /// Permanently deletes a profile's data from the app. Nothing is sent to the accessory.
    func delete(_ profile: DeviceProfile) async {
        await change { try await $0.delete(profile: profile.id) }
        try? exportService.removeFiles()
    }

    /// Keeps the stored history and reads the accessory's from the beginning, as a new one.
    func startNewHistory() async {
        guard canStartNewHistory, let profile else { return }
        let generation = DeviceGeneration(
            id: dependencies.makeID(), deviceID: profile.id, createdAt: dependencies.now()
        )
        let isStarted = await change { try await $0.startGeneration(generation) }
        if isStarted { sync() }
    }

    /// Stops any sync first, so that it cannot write to a profile being changed.
    @discardableResult
    private func change(_ action: (any EventRepository) async throws -> Void) async -> Bool {
        while let syncTask {
            syncTask.cancel()
            await syncTask.value
        }
        var result = Status.idle
        do {
            try await action(dependencies.repository)
        } catch {
            result = .failed(.storage)
        }
        coordinator = nil
        status = result
        await load()
        return result == .idle
    }

    // MARK: Accessory

    /// - Parameter rereadsHistory: Reads everything the accessory keeps, not just what is
    ///   new. Nothing is deleted.
    func sync(rereadsHistory: Bool = false) {
        run { coordinator, onProgress throws(SyncFailure) in
            .finished(try await coordinator.sync(rereadsHistory: rereadsHistory, onProgress: onProgress))
        }
    }

    func setSessionGap(milliseconds: Int64) {
        run { coordinator, onProgress throws(SyncFailure) in
            .configured(try await coordinator.setSessionGap(milliseconds: milliseconds, onProgress: onProgress))
        }
    }

    /// Joins the running sync if there is one.
    func syncAndWait() async {
        sync()
        await syncTask?.value
    }

    func waitUntilIdle() async {
        await syncTask?.value
    }

    func cancel() {
        syncTask?.cancel()
    }

    private func run(
        _ operation: @escaping (SyncCoordinator, @escaping SyncCoordinator.ProgressHandler) async throws(SyncFailure) -> Status
    ) {
        guard syncTask == nil, let profile, let coordinator = coordinator(for: profile) else { return }
        status = .syncing(.connecting)
        syncTask = Task {
            var result: Status
            do throws(SyncFailure) {
                result = try await operation(coordinator) { phase in await self.show(phase) }
            } catch {
                result = error == .cancelled ? .idle : .failed(error)
            }
            await load()
            status = result
            syncTask = nil
        }
    }

    private func show(_ phase: SyncPhase) {
        status = .syncing(phase)
    }

    private func coordinator(for profile: DeviceProfile) -> SyncCoordinator? {
        if let coordinator { return coordinator }
        guard let transport = dependencies.makeTransport(profile, snapshots.configuration?.configuration) else {
            return nil
        }
        coordinator = SyncCoordinator(
            deviceID: profile.id,
            client: ProtocolClient(transport: transport),
            repository: dependencies.repository,
            now: dependencies.now
        )
        return coordinator
    }
}

private extension EventRepository {
    /// Changes the stored profile rather than a copy that may be out of date.
    func modify(_ id: UUID, _ change: @Sendable (inout DeviceProfile) -> Void) async throws {
        guard var profile = try await profile(id) else { throw RepositoryError.profileNotFound }
        change(&profile)
        try await update(profile)
    }
}
