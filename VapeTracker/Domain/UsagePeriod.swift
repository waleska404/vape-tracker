import Foundation

/// A span of whole local days ending today.
enum UsagePeriod: Sendable, Hashable, CaseIterable {
    case today
    case last7Days
    case last30Days
    case all

    /// Start of the first day to start of tomorrow, or nil for the whole history. Days are
    /// counted with the calendar, since not all of them last 24 hours.
    func dates(now: Date, calendar: Calendar) -> Range<Date>? {
        let days = switch self {
        case .today: 1
        case .last7Days: 7
        case .last30Days: 30
        case .all: 0
        }
        guard days > 0 else { return nil }
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1 - days, to: today),
              let end = calendar.date(byAdding: .day, value: 1, to: today)
        else { return nil }
        return start..<end
    }
}

enum UserFilter: Sendable, Hashable, CaseIterable {
    case personal
    case guest
    case both

    func includes(_ userMode: UserMode) -> Bool {
        switch self {
        case .personal: userMode == .personal
        case .guest: userMode == .guest
        case .both: true
        }
    }
}
