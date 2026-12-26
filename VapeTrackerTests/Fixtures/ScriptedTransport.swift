import Foundation
@testable import VapeTracker

/// In-memory transport: each written command is answered with the chunks a closure returns.
actor ScriptedTransport: DeviceTransport {
    struct WriteFailure: Error {}

    private let respond: @Sendable (String) throws -> [Data]
    private var continuation: AsyncThrowingStream<Data, any Error>.Continuation?
    private(set) var commands: [String] = []
    private(set) var connectionCount = 0
    private(set) var disconnectionCount = 0

    init(chunks respond: @escaping @Sendable (String) throws -> [Data]) {
        self.respond = respond
    }

    init(lines respond: @escaping @Sendable (String) -> [String] = SampleCapture.respond) {
        self.respond = { [respond($0).wireData] }
    }

    func connect() -> AsyncThrowingStream<Data, any Error> {
        connectionCount += 1
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        self.continuation = continuation
        return stream
    }

    func write(_ data: Data) throws {
        let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        commands.append(command)
        for chunk in try respond(command) { continuation?.yield(chunk) }
    }

    func disconnect() {
        disconnectionCount += 1
        continuation?.finish()
        continuation = nil
    }

    func emit(_ data: Data) { continuation?.yield(data) }
    func dropConnection() { continuation?.finish() }
}
