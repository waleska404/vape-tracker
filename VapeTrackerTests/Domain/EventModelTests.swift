import Foundation
import Testing
@testable import VapeTracker

struct EventModelTests {
    @Test func timeExposesQualityAndEpochTogether() {
        #expect(EventTime.unknown.quality == .unknown)
        #expect(EventTime.unknown.epochMs == nil)
        #expect(EventTime.unknown.date == nil)
        #expect(EventTime.backfilled(epochMs: 5).quality == .backfilled)
        #expect(EventTime.synced(epochMs: 1_741_600_800_125).epochMs == 1_741_600_800_125)
    }

    @Test func dateKeepsMillisecondsInLocalTime() throws {
        let date = try #require(EventTime.synced(epochMs: 1_741_600_800_125).date)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Madrid")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        #expect(formatter.string(from: date) == "2025-03-10 11:00:00.125")
    }

    @Test func eventIdentityIsScopedToProfileAndGeneration() {
        let record = PuffRecord(
            eventID: 8, bootID: 3, startUptimeMs: nil, durationMs: 0, userMode: .guest, time: .unknown
        )
        func event(device: UUID, generation: UUID) -> PuffEvent {
            PuffEvent(
                deviceID: device, generationID: generation, record: record, source: .demo,
                importedAt: .distantPast, lastUpdatedAt: .distantPast
            )
        }
        let device = UUID(), generation = UUID()
        #expect(event(device: device, generation: generation).id == event(device: device, generation: generation).id)
        #expect(event(device: device, generation: generation).id != event(device: device, generation: UUID()).id)
        #expect(event(device: device, generation: generation).id != event(device: UUID(), generation: generation).id)
        #expect(event(device: device, generation: generation).id.description == "\(device):\(generation):8")
    }
}
