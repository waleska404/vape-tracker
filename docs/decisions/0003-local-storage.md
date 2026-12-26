# 0003: Local storage

Status: accepted, 2026-12-26

SwiftData, behind the `EventRepository` protocol, in `Application Support/VapeTracker.store`. No iCloud sync.

- **A page and its cursor are saved together or not at all.** Each operation uses a fresh context and saves once at the end, so any error discards everything.
- **Unique key `profile:generation:event`.** SwiftData silently overwrites on a unique collision, so the repository looks rows up and merges them first. The constraint is only a safety net.
- **Contradictions reject the page.** If a stored event comes back with a different power-on, uptime, duration or user, the data probably belongs to another device or generation. Nothing is stored and the cursor stays put.
- **Dates only improve.** `UNKNOWN` → `BACKFILLED` → `SYNCED`. A lost date is ignored. A different date of no better quality is discarded and reported in `PageCommit.dateConflictIDs`. With V0.8 this can happen to `BACKFILLED` events: once their anchor rotates out, the firmware calculates the date from the next one.
- **Pages cannot skip events.** A page requested beyond the committed cursor is rejected. Reading again from further back is allowed and never moves the cursor backwards.
- **The database is never deleted to recover.** If it cannot be opened, the app says so and leaves the file alone.
- **Versioned schema from the start.** Released versions are not edited; changes go in a new version with a migration stage.

## Open

- The store uses the system's default file protection and is included in device backups. Whether to exclude it is not decided.
- iOS 17 has no SwiftData indexes beyond unique attributes. Measure date queries with large histories before adding more.
