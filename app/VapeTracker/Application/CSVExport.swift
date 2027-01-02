import Foundation

/// Events as CSV (RFC 4180, UTF-8). Every field is a number, an identifier or a fixed word,
/// so nothing needs quoting and no field can be taken for a formula.
enum CSVExport {
    static let header = [
        "device_local_id", "generation_id", "event_id", "boot_id", "start_ms", "unix_utc",
        "datetime_utc", "datetime_local", "time_quality", "duration_ms", "user", "source",
    ]

    /// Keeps the order of `events`. Unknown dates and uptimes are left empty.
    static func text(for events: [PuffEvent], timeZone: TimeZone) -> String {
        var lines = [header.joined(separator: ",")]
        lines.reserveCapacity(events.count + 2)
        for event in events {
            let record = event.record
            let time = record.time.epochMs.map { Timestamp(epochMs: $0, timeZone: timeZone) }
            let fields: [String] = [
                event.deviceID.uuidString,
                event.generationID.uuidString,
                String(record.eventID),
                String(record.bootID),
                record.startUptimeMs.map { String($0) } ?? "",
                time?.unixSeconds ?? "",
                time?.utc ?? "",
                time?.local ?? "",
                record.time.quality.rawValue,
                String(record.durationMs),
                record.userMode.rawValue,
                event.source.rawValue,
            ]
            lines.append(fields.joined(separator: ","))
        }
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    /// Built from whole numbers, since fractional dates can lose a millisecond.
    private struct Timestamp {
        let unixSeconds: String
        let utc: String
        let local: String

        init(epochMs: Int64, timeZone: TimeZone) {
            let milliseconds = ((epochMs % 1000) + 1000) % 1000
            let seconds = (epochMs - milliseconds) / 1000
            let fraction = "." + Self.padded(milliseconds, to: 3)
            let date = Date(timeIntervalSince1970: Double(seconds))
            let offset = Int64(timeZone.secondsFromGMT(for: date))

            unixSeconds = String(seconds) + fraction
            utc = Self.civil(seconds) + fraction + "Z"
            let minutes = abs(offset) / 60
            local = Self.civil(seconds + offset) + fraction
                + (offset < 0 ? "-" : "+") + Self.padded(minutes / 60, to: 2) + ":" + Self.padded(minutes % 60, to: 2)
        }

        /// Date and time without a zone.
        private static func civil(_ seconds: Int64) -> String {
            String(Date(timeIntervalSince1970: Double(seconds)).formatted(.iso8601).dropLast())
        }

        private static func padded(_ value: Int64, to length: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, length - digits.count)) + digits
        }
    }
}

/// Writes the chosen events to a temporary file. Reads only: neither events nor cursors change.
struct ExportService: Sendable {
    struct Export: Sendable, Hashable {
        let url: URL
        let eventCount: Int
    }

    let repository: any EventRepository
    let now: @Sendable () -> Date
    let calendar: @Sendable () -> Calendar
    /// Holds only exported files. Emptied before every export.
    let directory: URL

    func export(
        _ profile: DeviceProfile, period: UsagePeriod, filter: UserFilter, quality: TimeQuality?
    ) async throws -> Export {
        let history = try await HistoryQuery(repository: repository, now: now, calendar: calendar)
            .events(device: profile.id, period: period, filter: filter, quality: quality)
        let events = history.days.flatMap(\.events) + history.undated
        var generationDates: [UUID: Date] = [:]
        for id in Set(events.map(\.generationID)) {
            generationDates[id] = try await repository.generation(id)?.createdAt
        }
        let sorted = events.sorted { first, second in
            guard first.generationID != second.generationID else { return first.record.eventID < second.record.eventID }
            let dates = (generationDates[first.generationID] ?? .distantPast, generationDates[second.generationID] ?? .distantPast)
            return dates.0 == dates.1
                ? first.generationID.uuidString < second.generationID.uuidString : dates.0 < dates.1
        }

        let calendar = calendar()
        let text = CSVExport.text(for: sorted, timeZone: calendar.timeZone)
        try removeFiles()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let day = now().formatted(Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day())
        let prefix = profile.source == .demo ? "vape-tracker-demo" : "vape-tracker"
        let url = directory.appending(path: "\(prefix)-\(day).csv")
        try Data(text.utf8).write(to: url, options: .atomic)
        return Export(url: url, eventCount: sorted.count)
    }

    /// Removes files left by earlier exports.
    func removeFiles() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
