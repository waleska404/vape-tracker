import Foundation
import Testing
@testable import VapeTracker

@Suite(.timeLimit(.minutes(1)))
struct ProtocolClientTests {
    private let short = ProtocolClient.Timeouts(single: .milliseconds(50), page: .milliseconds(50))

    private func connected(
        _ transport: ScriptedTransport, timeouts: ProtocolClient.Timeouts = .init()
    ) async throws -> ProtocolClient {
        let client = ProtocolClient(transport: transport, timeouts: timeouts)
        try await client.connect()
        return client
    }

    // MARK: Happy path

    @Test func downloadsTheWholeCaptureInTwoPages() async throws {
        let transport = ScriptedTransport()
        let client = try await connected(transport)

        let info = try await client.info()
        let first = try await client.events(after: 0, limit: info.maxPageSize)
        let second = try await client.events(after: first.nextCursor, limit: info.maxPageSize)
        let ack = try await client.acknowledge(through: second.nextCursor)

        #expect(first.records.map(\.eventID) == [2, 3, 4, 5, 6])
        #expect(first.nextCursor == 6 && first.hasMore)
        #expect(second.records.map(\.eventID) == [8, 9, 10, 11])
        #expect(second.nextCursor == 11 && !second.hasMore)
        #expect(!ack.isPersistent)

        let records = first.records + second.records
        let personal = records.filter { $0.userMode == .personal }
        let guest = records.filter { $0.userMode == .guest }
        #expect(personal.count == 5 && guest.count == 4)
        #expect(personal.map(\.durationMs).reduce(0, +) == 8250)
        #expect(guest.map(\.durationMs).reduce(0, +) == 9350)
        #expect(records.filter { $0.time == .unknown }.map(\.eventID) == [2, 3, 4, 5, 6])
        #expect(second.records.map(\.time.epochMs) == [
            1_741_600_800_125, 1_741_600_815_625, 1_741_600_845_145, 1_741_600_852_128,
        ])
        #expect(records.map(\.startUptimeMs) == [
            20_000, 30_250, 45_000, 70_000, 82_000, 100_000, 115_500, 145_020, 152_003,
        ])

        #expect(try await client.stats().personalCount == 5)
        #expect(await transport.commands == [
            "API INFO", "API EVENTS 0 5", "API EVENTS 6 5", "API ACK 11", "API STATS",
        ])
    }

    @Test func answersTheRemainingRequests() async throws {
        let client = try await connected(ScriptedTransport())
        #expect(try await client.deviceClock() == .synced(epochMs: 1_741_601_400_255))
        #expect(try await client.configuration().sessionGapMs == 600_000)
        #expect(try await client.setSessionGap(milliseconds: 600_000).sessionGapMs == 600_000)
        try await client.synchronizeClock(epochSeconds: 1_741_601_400)
        #expect(try await client.events(after: 11, limit: 5).records.isEmpty)
    }

    @Test func survivesFragmentationLogsAndUnknownTypes() async throws {
        let transport = ScriptedTransport(chunks: { command in
            var lines = SampleCapture.respond(to: command)
            lines.insert("Mode: GUEST", at: 0)
            lines.insert(#"{"type":"future"}"#, at: 1)
            return lines.wireData.map { Data([$0]) }
        })
        let client = try await connected(transport)
        #expect(try await client.events(after: 0, limit: 5).records.count == 5)
    }

    // MARK: Failures that keep the connection

    @Test func deviceErrorsEndTheRequestButNotTheConnection() async throws {
        let client = try await connected(ScriptedTransport(lines: {
            $0 == "API INFO" ? [SampleCapture.error("BUSY")] : SampleCapture.respond(to: $0)
        }))
        await #expect(throws: ProtocolError.device(.busy)) { try await client.info() }
        #expect(try await client.stats().guestCount == 4)
    }

    @Test func invalidArgumentsAreNeverSent() async throws {
        let transport = ScriptedTransport()
        let client = try await connected(transport)
        await #expect(throws: ProtocolError.invalidArgument) { try await client.events(after: 0, limit: 6) }
        #expect(await transport.commands.isEmpty)
    }

    @Test func allowsOneRequestAtATime() async throws {
        let transport = ScriptedTransport(lines: { _ in [] })
        let client = try await connected(transport)
        let first = Task { try await client.info() }
        while await transport.commands.isEmpty { await Task.yield() }

        await #expect(throws: ProtocolError.requestInFlight) { try await client.stats() }
        await transport.emit([SampleCapture.info].wireData)
        #expect(try await first.value.lastRecordID == 12)
    }

    @Test func ignoresMessagesNobodyAskedFor() async throws {
        let transport = ScriptedTransport()
        let client = try await connected(transport)
        await transport.emit([SampleCapture.stats, "{broken"].wireData)
        try await Task.sleep(for: .milliseconds(20))
        #expect(try await client.info().bootID == 4)
    }

    // MARK: Failures that close the connection

    @Test func requiresAConnection() async throws {
        let client = ProtocolClient(transport: ScriptedTransport())
        await #expect(throws: ProtocolError.notConnected) { try await client.info() }
        try await client.connect()
        await #expect(throws: ProtocolError.alreadyConnected) { try await client.connect() }
    }

    @Test func aLateAnswerIsNotTakenForTheNextRequest() async throws {
        let transport = ScriptedTransport(lines: { $0 == "API INFO" ? [] : SampleCapture.respond(to: $0) })
        let client = try await connected(transport, timeouts: short)

        await #expect(throws: ProtocolError.timedOut) { try await client.info() }
        await transport.emit([SampleCapture.stats].wireData)
        await #expect(throws: ProtocolError.notConnected) { try await client.stats() }

        try await client.connect()
        #expect(try await client.configuration().sessionGapMs == 600_000)
        #expect(await transport.connectionCount == 2)
        #expect(await transport.disconnectionCount == 1)
    }

    @Test func cancellationEndsTheRequest() async throws {
        let transport = ScriptedTransport(lines: { _ in [] })
        let client = try await connected(transport)
        let request = Task { try await client.info() }
        while await transport.commands.isEmpty { await Task.yield() }
        request.cancel()
        await #expect(throws: ProtocolError.cancelled) { try await request.value }
        await #expect(throws: ProtocolError.notConnected) { try await client.info() }
    }

    @Test func aCutMidPageLosesThePageAndCleansTheBuffer() async throws {
        let transport = ScriptedTransport(lines: { $0 == "API EVENTS 0 5" ? [] : SampleCapture.respond(to: $0) })
        let client = try await connected(transport)
        let request = Task { try await client.events(after: 0, limit: 5) }
        while await transport.commands.isEmpty { await Task.yield() }
        await transport.emit(SampleCapture.firstPage.wireData.prefix(200))
        await transport.dropConnection()
        await #expect(throws: ProtocolError.disconnected) { try await request.value }

        try await client.connect()
        #expect(try await client.info().bootID == 4)
    }

    @Test func aFailedWriteEndsTheRequest() async throws {
        let client = try await connected(ScriptedTransport(chunks: { _ in throw ScriptedTransport.WriteFailure() }))
        await #expect(throws: ProtocolError.disconnected) { try await client.info() }
    }

    @Test(arguments: [
        ([SampleCapture.stats], ProtocolError.unexpectedResponse),
        ([SampleCapture.firstPage[0]], .unexpectedResponse),
        ([#"{"type":"info","#], .malformedMessage),
        (["{" + String(repeating: "x", count: 5000)], .lineTooLong),
    ])
    func untrustworthyAnswersCloseTheConnection(lines: [String], error: ProtocolError) async throws {
        let client = try await connected(ScriptedTransport(lines: { _ in lines }))
        await #expect(throws: error) { try await client.info() }
        await #expect(throws: ProtocolError.notConnected) { try await client.info() }
    }

    @Test func aCorruptOrMissingRowInvalidatesThePage() async throws {
        var corrupt = SampleCapture.firstPage
        corrupt[2] = String(corrupt[2].prefix(40))
        let corruptClient = try await connected(ScriptedTransport(lines: { [corrupt] _ in corrupt }))
        await #expect(throws: ProtocolError.malformedMessage) { try await corruptClient.events(after: 0, limit: 5) }

        var incomplete = SampleCapture.firstPage
        incomplete.remove(at: 2)
        let incompleteClient = try await connected(ScriptedTransport(lines: { [incomplete] _ in incomplete }))
        await #expect(throws: ProtocolError.self) { try await incompleteClient.events(after: 0, limit: 5) }
    }

    @Test func confirmationsMustMatchWhatWasSent() async throws {
        let client = try await connected(ScriptedTransport(lines: { command in
            if command.hasPrefix("API ACK") { return [SampleCapture.ack] }
            if command.hasPrefix("API SYNC") { return [SampleCapture.sync] }
            return [SampleCapture.config]
        }))
        await #expect(throws: ProtocolError.self) { try await client.acknowledge(through: 6) }
        await #expect(throws: ProtocolError.self) { try await client.synchronizeClock(epochSeconds: 1_741_601_401) }
        await #expect(throws: ProtocolError.self) { try await client.setSessionGap(milliseconds: 300_000) }
    }
}
