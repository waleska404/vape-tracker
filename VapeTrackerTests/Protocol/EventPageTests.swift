import Testing
@testable import VapeTracker

struct EventPageTests {
    private func page(
        ids: [Int64], returned: Int? = nil, next: Int64, hasMore: Bool = false,
        oldest: Int64? = 2, newest: Int64? = 11, after: Int64 = 0, limit: Int = 5
    ) throws -> EventPage {
        let end = EventsEnd(
            returned: returned ?? ids.count, nextCursor: next, hasMore: hasMore,
            bounds: HistoryBounds(oldestEventID: oldest, newestEventID: newest, resetID: nil),
            isCursorBeforeRetained: false
        )
        let records = ids.map {
            PuffRecord(eventID: $0, bootID: 1, startUptimeMs: 0, durationMs: 1, userMode: .personal, time: .unknown)
        }
        return try end.page(records: records, after: after, limit: limit)
    }

    @Test func acceptsLegitimateGapsAndEmptyPages() throws {
        #expect(try page(ids: [6, 8, 11], next: 11, after: 5).nextCursor == 11)
        #expect(try page(ids: [], next: 11, after: 11).records.isEmpty)
        #expect(try page(ids: [], next: 0, oldest: nil, newest: nil).nextCursor == 0)
    }

    @Test func rejectsPagesThatBreakAnInvariant() {
        let pages: [() throws -> EventPage] = [
            { try page(ids: [2, 3], returned: 3, next: 3) },
            { try page(ids: [2, 3, 4], next: 4, limit: 2) },
            { try page(ids: [3, 2], next: 2) },
            { try page(ids: [2, 2], next: 2) },
            { try page(ids: [6], next: 6, after: 6) },
            { try page(ids: [2, 3], next: 4) },
            { try page(ids: [], next: 12, after: 11) },
            { try page(ids: [], next: 5, hasMore: true, after: 5) },
            { try page(ids: [2], next: 2, oldest: 3) },
            { try page(ids: [11], next: 11, newest: 10) },
            { try page(ids: [2], next: 2, oldest: nil, newest: nil) },
        ]
        for (index, page) in pages.enumerated() {
            #expect(throws: ProtocolError.self, "page \(index)") { try page() }
        }
    }
}
