import Foundation

/// Composition root. Everything non-deterministic the app needs is injected from here,
/// so features and use cases never reach for `Date()`, `Calendar.current` or `UUID()`.
struct AppDependencies: Sendable {
    var repository: any EventRepository
    /// Nil when the profile has no way to connect. Only demo profiles do for now. The last
    /// known configuration lets the simulated accessory remember it, as the real one does.
    var makeTransport: @Sendable (DeviceProfile, DeviceConfiguration?) -> (any DeviceTransport)?
    /// Civil time. Never use it to measure timeouts; use a monotonic `Clock` for that.
    var now: @Sendable () -> Date
    var calendar: @Sendable () -> Calendar
    var makeID: @Sendable () -> UUID
    var exportDirectory: URL

    static func live() throws -> AppDependencies {
        let directory = URL.applicationSupportDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return AppDependencies(
            repository: try SwiftDataEventRepository(url: directory.appending(path: "VapeTracker.store")),
            makeTransport: { profile, configuration in
                guard profile.source == .demo else { return nil }
                var accessory = SimulatedAccessory.demo(endingAt: profile.createdAt)
                if let configuration { accessory.sessionGapMs = configuration.sessionGapMs }
                return DemoTransport(accessory: accessory, now: { Date() }, latency: .milliseconds(40))
            },
            now: { Date() },
            calendar: { .autoupdatingCurrent },
            makeID: { UUID() },
            exportDirectory: URL.temporaryDirectory.appending(path: "Export")
        )
    }

    var exportService: ExportService {
        ExportService(repository: repository, now: now, calendar: calendar, directory: exportDirectory)
    }
}
