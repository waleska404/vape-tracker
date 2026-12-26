import Foundation
import SwiftUI

/// Composition root. Everything non-deterministic the app needs is injected from here,
/// so features and use cases never reach for `Date()`, `Calendar.current` or `UUID()`.
/// The event repository and the device transport are added here when they exist.
struct AppDependencies: Sendable {
    /// Civil time. Never use it to measure timeouts; use a monotonic `Clock` for that.
    var now: @Sendable () -> Date
    var calendar: @Sendable () -> Calendar
    var makeID: @Sendable () -> UUID

    static let live = AppDependencies(
        now: { Date() },
        calendar: { .autoupdatingCurrent },
        makeID: { UUID() }
    )
}

private struct AppDependenciesKey: EnvironmentKey {
    static let defaultValue = AppDependencies.live
}

extension EnvironmentValues {
    var dependencies: AppDependencies {
        get { self[AppDependenciesKey.self] }
        set { self[AppDependenciesKey.self] = newValue }
    }
}
