# 0008: iOS 26, history pages and UI tests

Status: accepted, 2026-12-26

## Minimum version

- **iOS 26 is the minimum.** iPhones on earlier versions cannot install the app. Tests run on iOS 26 and 27.
- The database schema is unchanged, so existing data needs no migration.

## History pages

- **The History tab loads about 50 events at a time, always in whole days**, and reads more when the end of the list appears.
- Filters by user and kind of date apply after reading. If few events match, each read goes further back, so a page is only short when the history ends.
- **Refreshing keeps every page already shown**, so syncing or coming back from a puff does not move the list.
- Events without a date are listed after the last page.
- Export, Summary and Sessions still read the whole period: they need all of it.

Reading the whole history ("All"), measured once in the simulator (debug build, iOS 26.0 and 27.3):

| Events | First page | Next page | Everything at once |
|---|---|---|---|
| 10,000 | under 0.01 s | under 0.01 s | 0.2 s |
| 100,000 | 0.04–0.05 s | 0.03–0.04 s | 2.0–2.4 s |

The worst case is filtering by a user with almost no events, which has to read everything: 2.2–2.4 s with 100,000.

## UI tests

- **They never touch the data of the installed app.** With `-uiTesting`, debug builds use a database in memory and separate settings. Release builds do not contain this code.
- `-replacedMemory` makes the simulated accessory come back with other records, to test the identity conflict and starting a new history.
- They include the system's accessibility audit of the four tabs, for labels, traits and touch areas. Chart bars are exempt from the touch area check: they are read, not tapped. Contrast, clipped text and Dynamic Type are not part of the audit.
