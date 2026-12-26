import Foundation

/// Brings one profile's stored history up to date with its accessory.
///
/// Progress is durable after every page, so recovery is simple: when the connection fails,
/// it reconnects and starts again from identification. That also means the state left by a
/// lost `SYNC` or `SET` is always read before deciding whether to send it again.
actor SyncCoordinator {
    typealias ProgressHandler = @Sendable (SyncPhase) async -> Void

    /// Keeps a sync from running forever while new events keep arriving.
    private static let minimumPageBudget = 20
    private static let largestClockDriftMs: Int64 = 30_000
    private static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

    private let deviceID: UUID
    private let client: ProtocolClient
    private let repository: any EventRepository
    private let now: @Sendable () -> Date
    private let clock: any Clock<Duration>
    /// From 0 to 1; lengthens retry delays by up to a quarter.
    private let jitter: @Sendable () -> Double
    private var isRunning = false

    init(
        deviceID: UUID,
        client: ProtocolClient,
        repository: any EventRepository,
        now: @escaping @Sendable () -> Date,
        clock: any Clock<Duration> = ContinuousClock(),
        jitter: @escaping @Sendable () -> Double = { .random(in: 0...1) }
    ) {
        self.deviceID = deviceID
        self.client = client
        self.repository = repository
        self.now = now
        self.clock = clock
        self.jitter = jitter
    }

    // MARK: Operations

    /// Downloads everything new. Cancelling the task stops it between pages, never halfway
    /// through saving one.
    /// - Parameter rereadsHistory: Reads the retained history from the beginning, to pick up
    ///   dates found since. Nothing is deleted.
    func sync(
        rereadsHistory: Bool = false, onProgress: @escaping ProgressHandler = { _ in }
    ) async throws(SyncFailure) -> SyncReport {
        var report = SyncReport()
        try await run(onProgress) { session in
            if rereadsHistory {
                try await self.repository.setNeedsHistoryRefresh(true, generation: session.generationID)
            }
            report.isClockUnsynced = try await !self.ensureClock(session)
            try await self.download(session, into: &report)
        }
        return report
    }

    /// Changes the accessory's session gap and returns the value it confirmed.
    func setSessionGap(
        milliseconds: Int64, onProgress: @escaping ProgressHandler = { _ in }
    ) async throws(SyncFailure) -> DeviceConfiguration {
        var confirmed: DeviceConfiguration?
        try await run(onProgress) { session in
            var configuration = try await self.whenFree(session) { try await self.client.configuration() }
            if configuration.sessionGapMs != milliseconds {
                configuration = try await self.whenFree(session) {
                    try await self.client.setSessionGap(milliseconds: milliseconds)
                }
            }
            try await self.repository.save(
                ConfigurationSnapshot(configuration: configuration, retrievedAt: self.now()), device: self.deviceID
            )
            confirmed = configuration
        }
        guard let confirmed else { throw .storage }
        return confirmed
    }

    // MARK: Connection

    private struct Session {
        let info: DeviceInfo
        let generationID: UUID
        let onProgress: ProgressHandler
    }

    /// Runs `body` on an identified connection, repeating it from the start if the
    /// connection fails.
    private func run(
        _ onProgress: @escaping ProgressHandler, body: (Session) async throws -> Void
    ) async throws(SyncFailure) {
        guard !isRunning else { throw .alreadyRunning }
        isRunning = true
        defer { isRunning = false }

        var retries = 0
        while true {
            do {
                try Task.checkCancellation()
                await onProgress(.connecting)
                try await connect()
                try await body(identify(onProgress))
                await client.disconnect()
                return
            } catch {
                await client.disconnect()
                let failure = Task.isCancelled ? .cancelled : SyncFailure(error)
                if case .identityConflict = failure { await noteIdentityConflict() }
                guard failure.isTransient, retries < Self.retryDelays.count else { throw failure }
                await onProgress(.waitingToReconnect)
                do { try await pause(retry: retries) } catch { throw .cancelled }
                retries += 1
            }
        }
    }

    private func connect() async throws {
        do {
            try await client.connect()
        } catch is CancellationError {
            throw SyncFailure.cancelled
        } catch {
            throw SyncFailure.connectionLost
        }
    }

    /// Checks that this can be the profile's accessory before anything is read into it.
    private func identify(_ onProgress: @escaping ProgressHandler) async throws -> Session {
        guard let profile = try await repository.profile(deviceID),
              let generation = try await repository.generation(profile.currentGenerationID)
        else {
            throw RepositoryError.profileNotFound
        }
        await onProgress(.identifying)
        let info = try await whenFree(onProgress) { try await self.client.info() }
        if let hardwareID = profile.hardwareID, hardwareID != info.hardwareID {
            throw SyncFailure.identityConflict(.differentHardware)
        }
        guard info.lastRecordID >= generation.lastCommittedCursor else {
            throw SyncFailure.identityConflict(.cursorAhead)
        }
        try await repository.observe(info, generation: generation.id, at: now())
        return Session(info: info, generationID: generation.id, onProgress: onProgress)
    }

    private func noteIdentityConflict() async {
        // Best effort: the failure being reported matters more than this one.
        guard let profile = try? await repository.profile(deviceID) else { return }
        try? await repository.markIdentityConflict(generation: profile.currentGenerationID)
    }

    // MARK: Clock

    /// Sets the accessory's clock if it is unset or clearly wrong. Returns false if it could
    /// not be set, which does not prevent reading the history.
    private func ensureClock(_ session: Session) async throws -> Bool {
        await session.onProgress(.checkingClock)
        let deviceClock = try await whenFree(session) { try await self.client.deviceClock() }
        if case .synced(let epochMs) = deviceClock {
            let nowMs = Int64(now().timeIntervalSince1970 * 1000)
            guard abs(epochMs - nowMs) > Self.largestClockDriftMs else { return true }
        }
        guard DeviceCommand.epochSecondsRange.contains(Int64(now().timeIntervalSince1970)) else { return false }

        await session.onProgress(.synchronizingClock)
        // Before sending: if the app dies in between, history is still read again.
        try await repository.setNeedsHistoryRefresh(true, generation: session.generationID)
        do {
            try await whenFree(session) {
                try await self.client.synchronizeClock(epochSeconds: Int64(self.now().timeIntervalSince1970))
            }
            return true
        } catch ProtocolError.device(let code) where code != .busy {
            return false
        }
    }

    // MARK: Download

    private func download(_ session: Session, into report: inout SyncReport) async throws {
        guard let generation = try await repository.generation(session.generationID) else {
            throw RepositoryError.generationNotFound
        }
        let isRefresh = generation.needsHistoryRefresh
        let limit = min(session.info.maxPageSize, DeviceCommand.pageLimitRange.upperBound)
        var info = session.info
        var cursor = isRefresh ? 0 : generation.lastCommittedCursor
        let expected = cursor == 0 ? info.retainedEventCount : nil
        // Always enough for what is retained now, so a refresh can finish.
        var remainingPages = max(Self.minimumPageBudget, info.retainedEventCount / limit + 2)
        var received = 0

        report.hasMore = true
        while report.hasMore, remainingPages > 0 {
            try Task.checkCancellation()
            remainingPages -= 1
            await session.onProgress(.downloading(received: received, expected: expected))
            let page = try await whenFree(session) { [cursor] in
                try await self.client.events(after: cursor, limit: limit)
            }
            if let resetID = page.bounds.resetID, resetID != info.bounds.resetID {
                // Someone reset the accessory meanwhile. Take note of it before moving on.
                info = try await identify(session.onProgress).info
                continue
            }
            let commit = try await repository.commit(
                page, requestedAfter: cursor, generation: session.generationID, at: now()
            )
            report.insertedCount += commit.insertedCount
            report.enrichedCount += commit.enrichedCount
            report.dateConflictIDs.formUnion(commit.dateConflictIDs)
            received += page.records.count
            cursor = page.nextCursor
            report.hasMore = page.hasMore
            try await acknowledge(cursor, session)
        }
        guard !report.hasMore else { return }

        await session.onProgress(.finishing)
        let stats = try await whenFree(session) { try await self.client.stats() }
        let configuration = try await whenFree(session) { try await self.client.configuration() }
        let date = now()
        try await repository.completeSync(
            stats: StatsSnapshot(stats: stats, bootID: info.bootID, retrievedAt: date),
            configuration: ConfigurationSnapshot(configuration: configuration, retrievedAt: date),
            endsRefresh: isRefresh,
            generation: session.generationID,
            at: date
        )
    }

    /// The page is already stored and the accessory deletes nothing on an ACK, so a
    /// rejected one changes nothing.
    private func acknowledge(_ cursor: Int64, _ session: Session) async throws {
        do {
            _ = try await whenFree(session) { try await self.client.acknowledge(through: cursor) }
        } catch ProtocolError.device {}
    }

    // MARK: Retries

    private func whenFree<Value: Sendable>(
        _ session: Session, _ request: () async throws -> Value
    ) async throws -> Value {
        try await whenFree(session.onProgress, request)
    }

    /// Repeats a request a few times while the accessory is busy. Busy requests were not
    /// executed, so repeating any of them is safe.
    private func whenFree<Value: Sendable>(
        _ onProgress: ProgressHandler, _ request: () async throws -> Value
    ) async throws -> Value {
        for retry in Self.retryDelays.indices {
            do {
                return try await request()
            } catch ProtocolError.device(.busy) {
                await onProgress(.waitingBusy)
                try await pause(retry: retry)
            }
        }
        return try await request()
    }

    private func pause(retry: Int) async throws {
        try await clock.sleep(for: Self.retryDelays[retry] * (1 + jitter() / 4))
    }
}
