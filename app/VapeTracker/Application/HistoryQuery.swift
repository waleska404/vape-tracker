import Foundation

struct EventHistory: Sendable, Hashable {
    struct Day: Sendable, Hashable, Identifiable {
        let start: Date
        /// Most recent first.
        let events: [PuffEvent]

        var id: Date { start }
    }

    /// Most recent first. Only days with events.
    private(set) var days: [Day]
    /// Empty when a period is selected: these events cannot be placed in one.
    let undated: [PuffEvent]
    /// Undated events for the same user that are not listed.
    let hiddenUndatedCount: Int
    /// Where the next page starts, or nil if every day is here.
    private(set) var next: Date?

    /// The oldest day read so far, with or without matching events.
    var readThrough: Date? { next ?? days.last?.start }

    mutating func append(_ page: DayPage) {
        days += page.days
        next = page.next
    }
}

/// Whole days of the history, most recent first.
struct DayPage: Sendable, Hashable {
    var days: [EventHistory.Day] = []
    /// Events before this date have not been read. Nil at the end of the history.
    var next: Date?
}

struct SessionHistory: Sendable, Hashable {
    struct Day: Sendable, Hashable, Identifiable {
        let start: Date
        let sessions: [PuffSession]

        var id: Date { start }
    }

    let days: [Day]
    let undated: [PuffSession]
    let gapMs: Int64

    var count: Int { undated.count + days.reduce(0) { $0 + $1.sessions.count } }
}

/// How an event relates to the ones around it.
struct EventContext: Sendable, Hashable {
    let gapMs: Int64?
    let session: PuffSession?
}

/// Reads events and sessions of a profile, across all its generations.
struct HistoryQuery: Sendable {
    let repository: any EventRepository
    let now: @Sendable () -> Date
    let calendar: @Sendable () -> Calendar
    var pageSize = 50

    /// Everything that matches, in one go.
    /// - Parameter quality: Only events with this kind of date, or nil for all of them.
    func events(
        device id: UUID, period: UsagePeriod, filter: UserFilter, quality: TimeQuality?
    ) async throws -> EventHistory {
        let calendar = calendar()
        let dated = quality == .unknown ? [] : try await repository
            .datedEvents(device: id, in: period.dates(now: now(), calendar: calendar))
            .filter { Self.matches($0, filter: filter, quality: quality) }
        return try await history(
            DayPage(days: Self.days(of: dated, start: \.record.time, calendar: calendar).map(EventHistory.Day.init)),
            device: id, period: period, filter: filter, quality: quality
        )
    }

    /// The first page. Continue with `nextPage` and append the result.
    /// - Parameter date: Reads at least back to this date, to refresh what is already shown.
    func firstPage(
        device id: UUID, period: UsagePeriod, filter: UserFilter, quality: TimeQuality?, through date: Date? = nil
    ) async throws -> EventHistory {
        let page = quality == .unknown ? DayPage() : try await days(
            device: id, period: period, filter: filter, quality: quality, before: nil, through: date
        )
        return try await history(page, device: id, period: period, filter: filter, quality: quality)
    }

    func nextPage(
        device id: UUID, period: UsagePeriod, filter: UserFilter, quality: TimeQuality?, before date: Date
    ) async throws -> DayPage {
        try await days(device: id, period: period, filter: filter, quality: quality, before: date, through: nil)
    }

    /// Reads whole days until there is a page of matching events or the history ends.
    private func days(
        device id: UUID, period: UsagePeriod, filter: UserFilter, quality: TimeQuality?, before: Date?, through: Date?
    ) async throws -> DayPage {
        let calendar = calendar()
        let dates = period.dates(now: now(), calendar: calendar) ?? .distantPast ..< .distantFuture
        var end = min(before ?? dates.upperBound, dates.upperBound)
        var events: [PuffEvent] = []
        var next: Date?
        var limit = pageSize
        while end > dates.lowerBound {
            try Task.checkCancellation()
            var batch = try await repository.latestEvents(device: id, in: dates.lowerBound..<end, limit: limit)
            next = nil
            if batch.count == limit, let oldest = batch.last?.record.time.date {
                // The limit may have cut the oldest day short: read that one in full.
                let day = calendar.startOfDay(for: oldest)
                let start = max(day, dates.lowerBound)
                let dayEnd = min(calendar.date(byAdding: .day, value: 1, to: day) ?? end, end)
                batch.removeAll { $0.record.time.date.map { $0 < dayEnd } ?? true }
                batch += try await repository.datedEvents(device: id, in: start..<dayEnd)
                next = start > dates.lowerBound ? start : nil
            }
            events += batch.filter { Self.matches($0, filter: filter, quality: quality) }
            guard let start = next else { break }
            end = start
            if events.count >= pageSize, through.map({ start <= $0 }) ?? true { break }
            // Few of these events match: look further back each time.
            limit *= 4
        }
        return DayPage(
            days: Self.days(of: events, start: \.record.time, calendar: calendar).map(EventHistory.Day.init), next: next
        )
    }

    private static func matches(_ event: PuffEvent, filter: UserFilter, quality: TimeQuality?) -> Bool {
        filter.includes(event.record.userMode) && (quality == nil || quality == event.record.time.quality)
    }

    /// Adds the events without a date.
    private func history(
        _ page: DayPage, device id: UUID, period: UsagePeriod, filter: UserFilter, quality: TimeQuality?
    ) async throws -> EventHistory {
        let undated = try await repository.undatedEvents(device: id)
            .filter { Self.matches($0, filter: filter, quality: quality) }
        // Asking for undated events is asking to leave periods aside.
        let showsUndated = period == .all || quality == .unknown
        return EventHistory(
            days: page.days,
            undated: showsUndated ? undated.sorted(by: Self.isMoreRecent) : [],
            hiddenUndatedCount: showsUndated ? 0 : undated.count,
            next: page.next
        )
    }

    /// Sessions that start in the period. Those without a date are only in the whole history.
    /// - Parameter gapOverrideMs: Replaces the gap set in the accessory.
    func sessions(
        device id: UUID, period: UsagePeriod, filter: UserFilter, gapOverrideMs: Int64?
    ) async throws -> SessionHistory {
        let dates = period.dates(now: now(), calendar: calendar())
        return try await sessions(
            among: eventsForSessions(device: id, around: dates), device: id, in: dates,
            filter: filter, gapOverrideMs: gapOverrideMs
        )
    }

    /// Same as above for events already read with `eventsForSessions`.
    func sessions(
        among events: [PuffEvent], device id: UUID, in dates: Range<Date>?, filter: UserFilter, gapOverrideMs: Int64?
    ) async throws -> SessionHistory {
        let calendar = calendar()
        let gapMs = try await sessionGapMs(device: id, override: gapOverrideMs)
        let sessions = try await allSessions(from: events, gapMs: gapMs)
            .filter { filter.includes($0.userMode) }
        let dated = sessions.filter { session in
            session.start.date.map { dates?.contains($0) ?? true } ?? false
        }
        return SessionHistory(
            days: Self.days(of: dated, start: \.start, calendar: calendar).map(SessionHistory.Day.init),
            undated: dates == nil
                ? sessions.filter { $0.start == .unknown }
                    .sorted { Self.isMoreRecent($0.entries[0].event, $1.entries[0].event) }
                : [],
            gapMs: gapMs
        )
    }

    func context(of event: PuffEvent, gapOverrideMs: Int64?) async throws -> EventContext {
        let gapMs = try await sessionGapMs(device: event.deviceID, override: gapOverrideMs)
        let dates = event.record.time.date.map { $0..<$0.addingTimeInterval(0.001) }
        let sessions = try await allSessions(
            from: eventsForSessions(device: event.deviceID, around: dates), gapMs: gapMs
        )
        let previous = try await repository.event(before: event.record.eventID, generation: event.generationID)
        return EventContext(
            gapMs: previous.flatMap { event.record.gap(since: $0.record) },
            session: sessions.first { $0.entries.contains { $0.id == event.id } }
        )
    }

    /// Every event needed to build the sessions that touch `dates`, or all events if nil.
    func eventsForSessions(device id: UUID, around dates: Range<Date>?) async throws -> [PuffEvent] {
        // A day more on each side, so that sessions crossing the limits are complete. The
        // longest gap is one hour: only a session lasting over a day could be cut.
        let margin: TimeInterval = 86_400
        let widened = dates.map { $0.lowerBound.addingTimeInterval(-margin)..<$0.upperBound.addingTimeInterval(margin) }
        return try await repository.datedEvents(device: id, in: widened) + repository.undatedEvents(device: id)
    }

    // MARK: Helpers

    private func sessionGapMs(device id: UUID, override: Int64?) async throws -> Int64 {
        if let override { return override }
        return try await repository.snapshots(device: id).configuration?.configuration.sessionGapMs
            ?? DeviceConfiguration.defaultSessionGapMs
    }

    private func allSessions(from events: [PuffEvent], gapMs: Int64) async throws -> [PuffSession] {
        var sessions: [PuffSession] = []
        for (generationID, events) in Dictionary(grouping: events, by: \.generationID) {
            let coverage = try await repository.generation(generationID)?.coverage
            sessions += SessionBuilder.sessions(
                from: events, gapMs: gapMs,
                mayHaveLostEvents: coverage == .possibleGap || coverage == .identityConflict
            )
        }
        return sessions
    }

    private static func days<Element>(
        of elements: [Element], start: KeyPath<Element, EventTime>, calendar: Calendar
    ) -> [(start: Date, events: [Element])] {
        let dated = elements
            .compactMap { element in element[keyPath: start].date.map { (date: $0, element: element) } }
            .sorted { $0.date > $1.date }
        var days: [(start: Date, events: [Element])] = []
        for (date, element) in dated {
            let day = calendar.startOfDay(for: date)
            if days.last?.start == day {
                days[days.count - 1].events.append(element)
            } else {
                days.append((day, [element]))
            }
        }
        return days
    }

    private static func isMoreRecent(_ first: PuffEvent, _ second: PuffEvent) -> Bool {
        guard first.generationID == second.generationID else { return first.importedAt > second.importedAt }
        return first.record.eventID > second.record.eventID
    }
}
