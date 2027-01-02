import Foundation

extension SimulatedAccessory {
    /// Two weeks of invented use ending shortly before `date`: personal and guest puffs,
    /// one power-on never synchronized, one synchronized late and one puff across midnight.
    ///
    /// The result depends only on `date`. Building it again from the profile's creation date
    /// gives the same records after the app is relaunched.
    static func demo(endingAt date: Date) -> SimulatedAccessory {
        let day: Int64 = 86_400_000
        let hour: Int64 = 3_600_000
        let endMs = Int64(date.timeIntervalSince1970 * 1000)
        let today = endMs - endMs % day
        var random = SplitMix64(state: 2)
        var accessory = SimulatedAccessory(poweredOnAtMs: today - 13 * day, slotCount: 512, board: "SIMULATED")

        for daysAgo in (1...13).reversed() {
            let start = today - Int64(daysAgo) * day + 8 * hour
            accessory.reboot(atMs: start)
            let isNeverSynchronized = daysAgo == 9
            let isSynchronizedLate = daysAgo == 5
            if !isNeverSynchronized, !isSynchronizedLate {
                accessory.synchronizeClock(epochSeconds: start / 1000)
            }
            for session in 0..<Int.random(in: 1...3, using: &random) {
                let isGuest = Int.random(in: 0..<5, using: &random) == 0
                var moment = start + Int64(session) * 4 * hour + Int64.random(in: 60_000...3 * hour, using: &random)
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    let duration = Int64.random(in: 800...3200, using: &random)
                    accessory.recordPuff(atMs: moment, durationMs: duration, by: isGuest ? .guest : .personal)
                    moment += duration + Int64.random(in: 8_000...90_000, using: &random)
                }
            }
            if isSynchronizedLate {
                accessory.advance(toMs: start + 13 * hour)
                accessory.synchronizeClock(epochSeconds: (start + 13 * hour) / 1000)
            }
            if daysAgo == 3 {
                accessory.recordPuff(atMs: start + 16 * hour - 1000, durationMs: 2400, by: .personal)
            }
        }

        // The last hours, so that recent periods are not empty.
        accessory.reboot(atMs: max(today - 7 * hour, endMs - 3 * hour))
        accessory.synchronizeClock(epochSeconds: max(today - 7 * hour, endMs - 3 * hour) / 1000)
        for minutesAgo: Int64 in [95, 94, 92, 20, 19] {
            accessory.recordPuff(atMs: endMs - minutesAgo * 60_000, durationMs: 1200 + minutesAgo * 10, by: .personal)
        }
        accessory.reboot(atMs: endMs)
        return accessory
    }
}

/// Small deterministic generator. The system one cannot be seeded.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
