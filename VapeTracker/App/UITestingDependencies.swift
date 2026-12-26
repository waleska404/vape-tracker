#if DEBUG
import Foundation
import Synchronization

extension AppDependencies {
    /// Dependencies for UI tests, which must not touch the data of the installed app: the
    /// database is in memory, and settings are separate and start empty.
    ///
    /// - `-uiTesting`: turns this on.
    /// - `-skipWelcome`: starts as if the welcome screen had been seen.
    /// - `-replacedMemory`: after its first connection, the simulated accessory reconnects
    ///   as if its memory had been replaced.
    static func uiTesting(arguments: [String]) throws -> AppDependencies? {
        guard arguments.contains("-uiTesting") else { return nil }
        var dependencies = try live(repository: SwiftDataEventRepository(url: nil))
        let suite = "uiTesting"
        dependencies.settingsSuite = suite
        dependencies.settings.removePersistentDomain(forName: suite)
        dependencies.settings.set(arguments.contains("-skipWelcome"), forKey: RootTabView.hasSeenWelcomeKey)
        guard arguments.contains("-replacedMemory") else { return dependencies }

        let connections = Counter()
        let makeTransport = dependencies.makeTransport
        dependencies.makeTransport = { profile, configuration in
            guard connections.next() > 1 else { return makeTransport(profile, configuration) }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            var accessory = SimulatedAccessory(poweredOnAtMs: nowMs - 60_000)
            accessory.recordPuff(atMs: nowMs - 30_000, durationMs: 1000, by: .personal)
            return DemoTransport(accessory: accessory, now: { Date() })
        }
        return dependencies
    }

    private final class Counter: Sendable {
        private let value = Mutex(0)

        func next() -> Int {
            value.withLock {
                $0 += 1
                return $0
            }
        }
    }
}
#endif
