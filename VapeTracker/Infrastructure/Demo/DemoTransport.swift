import Foundation

/// Connects to a simulated accessory. It speaks the real protocol, so everything above the
/// transport runs exactly as it will with hardware.
actor DemoTransport: DeviceTransport {
    struct ConnectionRefused: Error {}

    /// Something that goes wrong once, with the next command that starts with `command`.
    struct Fault: Sendable {
        enum Effect: Sendable {
            case busy
            /// The accessory never receives the command.
            case loseCommand
            /// The accessory executes the command but its answer never arrives.
            case loseAnswer
            /// The connection drops halfway through the answer's line at this index.
            case disconnect(atLine: Int)
            case corrupt(line: Int)
        }

        let command: String
        let effect: Effect
    }

    private(set) var accessory: SimulatedAccessory
    private(set) var commands: [String] = []
    private(set) var connectionCount = 0
    private var faults: [Fault]
    private var refusedConnections: Int
    private let chunkSize: Int
    private let latency: Duration
    private let now: @Sendable () -> Date
    private var continuation: AsyncThrowingStream<Data, any Error>.Continuation?

    init(
        accessory: SimulatedAccessory,
        now: @escaping @Sendable () -> Date,
        latency: Duration = .zero,
        chunkSize: Int = 20,
        faults: [Fault] = [],
        refusedConnections: Int = 0
    ) {
        self.accessory = accessory
        self.now = now
        self.latency = latency
        self.chunkSize = chunkSize
        self.faults = faults
        self.refusedConnections = refusedConnections
    }

    /// Changes the accessory from the outside, as if someone used it.
    func operate(_ action: @Sendable (inout SimulatedAccessory) -> Void) {
        action(&accessory)
    }

    func inject(_ fault: Fault) {
        faults.append(fault)
    }

    func connect() throws -> AsyncThrowingStream<Data, any Error> {
        connectionCount += 1
        guard refusedConnections == 0 else {
            refusedConnections -= 1
            throw ConnectionRefused()
        }
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        self.continuation = continuation
        return stream
    }

    func write(_ data: Data) async throws {
        if latency > .zero { try await Task.sleep(for: latency) }
        guard let continuation else { throw ConnectionRefused() }
        let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        commands.append(command)

        let faultIndex = faults.firstIndex { command.hasPrefix($0.command) }
        let effect = faultIndex.map { faults.remove(at: $0).effect }
        if case .loseCommand = effect { return }
        if case .busy = effect {
            send([#"{"type":"error","code":"BUSY"}"#], to: continuation)
            return
        }

        accessory.advance(toMs: Int64(now().timeIntervalSince1970 * 1000))
        var lines = accessory.respond(to: command)
        switch effect {
        case .loseAnswer:
            break
        case .corrupt(let index):
            lines[index] = String(lines[index].dropLast(5))
            send(lines, to: continuation)
        case .disconnect(let index):
            send(Array(lines[..<index]), to: continuation)
            continuation.yield(Data(lines[index].utf8.prefix(lines[index].utf8.count / 2)))
            continuation.finish()
            self.continuation = nil
        case .busy, .loseCommand, nil:
            send(lines, to: continuation)
        }
    }

    func disconnect() {
        continuation?.finish()
        continuation = nil
    }

    /// Splits the bytes without regard for lines, as a radio link would.
    private func send(_ lines: [String], to continuation: AsyncThrowingStream<Data, any Error>.Continuation) {
        var bytes = Data(lines.map { $0 + "\r\n" }.joined().utf8)[...]
        while !bytes.isEmpty {
            continuation.yield(Data(bytes.prefix(chunkSize)))
            bytes = bytes.dropFirst(chunkSize)
        }
    }
}
