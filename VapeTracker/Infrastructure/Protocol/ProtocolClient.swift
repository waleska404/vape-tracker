import Foundation

/// Typed request/response access to an accessory over a byte transport.
///
/// Protocol v1 has no request ID, so an answer can only be matched by order: one request
/// is in flight at a time, and any failure that leaves the stream position uncertain
/// (timeout, cancellation, corrupt or unexpected message) closes the connection. The
/// caller must `connect()` again, which prevents a late answer from being taken as the
/// answer to a newer request.
///
/// It never retries. `SYNC` and `SET` in particular must not be blindly resent: read
/// `clock()` or `configuration()` first to learn whether the lost request took effect.
actor ProtocolClient {
    struct Timeouts: Sendable {
        var single: Duration = .seconds(5)
        var page: Duration = .seconds(10)
    }

    private struct Pending {
        let id: Int
        let command: DeviceCommand
        let continuation: CheckedContinuation<Reply, any Error>
        var records: [PuffRecord] = []
        var timeout: Task<Void, Never>?
    }

    private enum Reply: Sendable {
        case message(DeviceMessage)
        case page(EventPage)
    }

    private enum Connection {
        case closed
        case opening
        case open(reader: Task<Void, Never>)
    }

    private let transport: any DeviceTransport
    private let clock: any Clock<Duration>
    private let timeouts: Timeouts

    private var connection = Connection.closed
    /// Changes whenever a connection is opened or closed; stale callbacks carry an old value.
    private var connectionID = 0
    private var teardown: Task<Void, Never>?
    private var framer = LineFramer()
    private var pending: Pending?
    private var lastRequestID = 0

    init(
        transport: any DeviceTransport,
        clock: any Clock<Duration> = ContinuousClock(),
        timeouts: Timeouts = Timeouts()
    ) {
        self.transport = transport
        self.clock = clock
        self.timeouts = timeouts
    }

    // MARK: Connection

    func connect() async throws {
        guard case .closed = connection else { throw ProtocolError.alreadyConnected }
        connection = .opening
        connectionID += 1
        let id = connectionID

        await teardown?.value
        guard id == connectionID else { throw ProtocolError.disconnected }

        let bytes: AsyncThrowingStream<Data, any Error>
        do {
            bytes = try await transport.connect()
        } catch {
            if id == connectionID { connection = .closed }
            throw error
        }
        guard id == connectionID else { throw ProtocolError.disconnected }

        framer = LineFramer()
        connection = .open(reader: Task {
            do {
                for try await chunk in bytes {
                    receive(chunk, connection: id)
                }
            } catch {
                // How the connection ended does not matter: any pending request is lost.
            }
            close(connection: id, failingWith: .disconnected)
        })
    }

    func disconnect() async {
        close(connection: connectionID, failingWith: .disconnected)
        await teardown?.value
    }

    private func close(connection id: Int, failingWith error: ProtocolError) {
        guard id == connectionID else { return }
        if case .closed = connection { return }
        if case .open(let reader) = connection { reader.cancel() }
        connection = .closed
        connectionID += 1
        framer = LineFramer()

        let previous = teardown
        teardown = Task { [transport] in
            await previous?.value
            await transport.disconnect()
        }
        finish(.failure(error))
    }

    // MARK: Requests

    func info() async throws -> DeviceInfo {
        guard case .message(.info(let info)) = try await send(.info) else {
            throw ProtocolError.unexpectedResponse
        }
        return info
    }

    func stats() async throws -> DeviceStats {
        guard case .message(.stats(let stats)) = try await send(.stats) else {
            throw ProtocolError.unexpectedResponse
        }
        return stats
    }

    func deviceClock() async throws -> DeviceClock {
        guard case .message(.clock(let clock)) = try await send(.clock) else {
            throw ProtocolError.unexpectedResponse
        }
        return clock
    }

    func configuration() async throws -> DeviceConfiguration {
        guard case .message(.config(let config)) = try await send(.config) else {
            throw ProtocolError.unexpectedResponse
        }
        return config
    }

    func events(after cursor: Int64, limit: Int) async throws -> EventPage {
        guard case .page(let page) = try await send(.events(after: cursor, limit: limit)) else {
            throw ProtocolError.unexpectedResponse
        }
        return page
    }

    /// Call only after the events up to `cursor` are durably stored.
    @discardableResult
    func acknowledge(through cursor: Int64) async throws -> CursorAcknowledgement {
        guard case .message(.acknowledgement(let ack)) = try await send(.acknowledge(through: cursor)) else {
            throw ProtocolError.unexpectedResponse
        }
        guard ack.receivedCursor == cursor, ack.highestCursor >= cursor else {
            throw ProtocolError.inconsistentData("ack does not match the request")
        }
        return ack
    }

    /// Sets the accessory's clock. On success, retained history must be read again from
    /// cursor 0: events of this power-on may now have a reconstructed date.
    func synchronizeClock(epochSeconds: Int64) async throws {
        guard case .message(.clockSynchronized(let confirmed)) =
            try await send(.synchronizeClock(epochSeconds: epochSeconds))
        else {
            throw ProtocolError.unexpectedResponse
        }
        guard confirmed == epochSeconds else {
            throw ProtocolError.inconsistentData("sync does not match the request")
        }
    }

    func setSessionGap(milliseconds: Int64) async throws -> DeviceConfiguration {
        guard case .message(.config(let config)) =
            try await send(.setSessionGap(milliseconds: milliseconds))
        else {
            throw ProtocolError.unexpectedResponse
        }
        guard config.sessionGapMs == milliseconds else {
            throw ProtocolError.inconsistentData("config does not match the request")
        }
        return config
    }

    private func send(_ command: DeviceCommand) async throws -> Reply {
        let line = try command.encoded()
        guard case .open = connection else { throw ProtocolError.notConnected }
        guard pending == nil else { throw ProtocolError.requestInFlight }
        guard !Task.isCancelled else { throw ProtocolError.cancelled }

        lastRequestID += 1
        let requestID = lastRequestID
        let connectionID = connectionID

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Registered before writing, since the answer may arrive during the write.
                pending = Pending(id: requestID, command: command, continuation: continuation)
                pending?.timeout = Task { [clock] in
                    guard (try? await clock.sleep(for: timeout(for: command))) != nil else { return }
                    abandon(request: requestID, error: .timedOut)
                }
                Task {
                    do {
                        try await transport.write(line)
                    } catch {
                        close(connection: connectionID, failingWith: .disconnected)
                    }
                }
            }
        } onCancel: {
            Task { await abandon(request: requestID, error: .cancelled) }
        }
    }

    private func timeout(for command: DeviceCommand) -> Duration {
        if case .events = command { timeouts.page } else { timeouts.single }
    }

    private func abandon(request id: Int, error: ProtocolError) {
        guard pending?.id == id else { return }
        close(connection: connectionID, failingWith: error)
    }

    private func finish(_ result: Result<Reply, ProtocolError>) {
        guard let finished = pending else { return }
        pending = nil
        finished.timeout?.cancel()
        finished.continuation.resume(with: result.mapError { $0 as any Error })
    }

    // MARK: Responses

    private func receive(_ chunk: Data, connection id: Int) {
        guard id == connectionID else { return }
        for output in framer.append(chunk) {
            // Nothing is being waited for, so there is nothing to answer or to desynchronize.
            guard pending != nil else { continue }
            do throws(ProtocolError) {
                switch output {
                case .failure(let error): throw error
                case .json(let line): try handle(DeviceMessage(jsonLine: line))
                }
            } catch {
                if case .unsupportedProtocolVersion = error {
                    // A complete answer: the caller can stay connected and report it.
                    finish(.failure(error))
                } else {
                    close(connection: id, failingWith: error)
                    return
                }
            }
        }
    }

    private func handle(_ message: DeviceMessage) throws(ProtocolError) {
        guard let command = pending?.command else { return }
        switch (command, message) {
        case (_, .unknown):
            break
        case (_, .error(let code)):
            finish(.failure(.device(code)))
        case (.events, .event(let record)):
            pending?.records.append(record)
        case (.events(let cursor, let limit), .eventsEnd(let end)):
            let records = pending?.records ?? []
            finish(.success(.page(try end.page(records: records, after: cursor, limit: limit))))
        case (.info, .info), (.stats, .stats), (.clock, .clock), (.config, .config),
             (.setSessionGap, .config), (.acknowledge, .acknowledgement),
             (.synchronizeClock, .clockSynchronized):
            finish(.success(.message(message)))
        default:
            throw .unexpectedResponse
        }
    }
}
