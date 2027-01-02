import Foundation

/// A byte pipe to an accessory. It knows nothing about lines, commands or events.
protocol DeviceTransport: Sendable {
    /// Opens a connection and returns its incoming bytes, split arbitrarily.
    ///
    /// The stream belongs to this connection alone: it finishes when the connection
    /// ends (throwing if it failed) and never carries bytes from an earlier one.
    func connect() async throws -> AsyncThrowingStream<Data, any Error>
    func write(_ data: Data) async throws
    func disconnect() async
}
