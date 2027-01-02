import Testing
@testable import VapeTracker

struct EventMergeTests {
    private func record(
        id: Int64 = 8, boot: Int64 = 3, uptime: Int64? = 100, duration: Int64 = 2000,
        user: UserMode = .personal, time: EventTime = .unknown
    ) -> PuffRecord {
        PuffRecord(eventID: id, bootID: boot, startUptimeMs: uptime, durationMs: duration, userMode: user, time: time)
    }

    @Test(arguments: [
        // stored, incoming, expected, conflict
        (EventTime.unknown, EventTime.unknown, EventTime.unknown, false),
        (.unknown, .backfilled(epochMs: 5), .backfilled(epochMs: 5), false),
        (.unknown, .synced(epochMs: 5), .synced(epochMs: 5), false),
        (.backfilled(epochMs: 5), .synced(epochMs: 6), .synced(epochMs: 6), false),
        (.backfilled(epochMs: 5), .unknown, .backfilled(epochMs: 5), false),
        (.synced(epochMs: 5), .unknown, .synced(epochMs: 5), false),
        (.synced(epochMs: 5), .synced(epochMs: 5), .synced(epochMs: 5), false),
        (.synced(epochMs: 5), .backfilled(epochMs: 5), .synced(epochMs: 5), false),
        (.synced(epochMs: 5), .synced(epochMs: 6), .synced(epochMs: 5), true),
        (.synced(epochMs: 5), .backfilled(epochMs: 6), .synced(epochMs: 5), true),
        (.backfilled(epochMs: 5), .backfilled(epochMs: 6), .backfilled(epochMs: 5), true),
    ])
    func keepsTheBestDate(stored: EventTime, incoming: EventTime, expected: EventTime, conflict: Bool) throws {
        let merged = try record(time: stored).merging(record(time: incoming))
        #expect(merged.record.time == expected)
        #expect(merged.hasDateConflict == conflict)
    }

    @Test func keepsTheKnownUptime() throws {
        #expect(try record(uptime: 100).merging(record(uptime: nil)).record.startUptimeMs == 100)
        #expect(try record(uptime: nil).merging(record(uptime: 100)).record.startUptimeMs == 100)
        #expect(try record(uptime: nil).merging(record(uptime: nil)).record.startUptimeMs == nil)
    }

    @Test func rejectsChangesToImmutableFields() {
        let cases: [(PuffRecord, EventConflict.Field)] = [
            (record(id: 9), .eventID),
            (record(boot: 4), .bootID),
            (record(uptime: 101), .startUptime),
            (record(duration: 2001), .duration),
            (record(user: .guest), .userMode),
        ]
        for (incoming, field) in cases {
            #expect(throws: EventConflict(eventID: 8, field: field)) { try record().merging(incoming) }
        }
    }
}
