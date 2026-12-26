import Foundation
import SwiftUI

/// Composition root. Everything non-deterministic the app needs is injected from here,
/// so features and use cases never reach for `Date()`, `Calendar.current` or `UUID()`.
/// The device transport is added here when it exists.
struct AppDependencies: Sendable {
    var repository: any EventRepository
    /// Civil time. Never use it to measure timeouts; use a monotonic `Clock` for that.
    var now: @Sendable () -> Date
    var calendar: @Sendable () -> Calendar
    var makeID: @Sendable () -> UUID

    static func live() throws -> AppDependencies {
        let directory = URL.applicationSupportDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return AppDependencies(
            repository: try SwiftDataEventRepository(url: directory.appending(path: "VapeTracker.store")),
            now: { Date() },
            calendar: { .autoupdatingCurrent },
            makeID: { UUID() }
        )
    }
}

private struct AppDependenciesKey: EnvironmentKey {
    static let defaultValue: AppDependencies? = nil
}

extension EnvironmentValues {
    /// Nil only outside the app's view hierarchy, such as in previews.
    var dependencies: AppDependencies? {
        get { self[AppDependenciesKey.self] }
        set { self[AppDependenciesKey.self] = newValue }
    }
}
