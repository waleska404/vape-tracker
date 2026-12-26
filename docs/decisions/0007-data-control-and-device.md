# 0007: Data control and accessory settings

Status: accepted, 2026-12-26

## Export

- **CSV, only when asked**, for the chosen period, user and kind of date, or for everything. The share sheet decides where it goes.
- `unix_utc` is in seconds with three decimals. Dates are ISO 8601, in UTC and in local time with its offset. Unknown dates and uptimes are empty.
- **No free text**, so nothing needs quoting and no field can be read as a formula. The accessory's name is left out.
- Order: generation, then event ID. Exporting changes neither events nor cursors.
- The file is temporary. It is removed on the next launch, the next export or when data is deleted.
- Importing CSV files is not implemented.

## Deleting and archiving

- **Deleting removes the profile and everything that belongs to it, including its cursor**, in a single save. If the accessory is connected again, the app starts over and downloads what it still keeps. The app says so before deleting.
- **Nothing is sent to the accessory.** The app never sends a reset.
- A running sync is stopped first, so it cannot write to a profile being deleted.
- **Archiving hides a profile and keeps its data.** Only one profile is active at a time.
- Deleting 10,000 events took 0.6–0.9 s and 100,000 took 6–11 s, measured once in the simulator (debug build).

## Accessory

- **The session gap shown is always one the accessory confirmed.** The gap chosen in the Sessions tab is separate and only affects the app.
- The simulated accessory gets its last confirmed gap back when the app is relaunched, as the real one keeps it in EEPROM.
- What the accessory reported is shown with its date, never as live.
- **If the records do not match**, the user can start a new generation. The old one is kept. This is not offered for different hardware, which needs its own profile.
- Battery and firmware updates are not shown: the prototype does not support them.

## Privacy

- The history is included in device backups, so that changing phones does not lose it, and relies on the system's encryption. There is no extra encryption or app lock.
- The privacy manifest declares no tracking and no collected data.
