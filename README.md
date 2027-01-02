# Vape Tracker

iOS companion app for a standalone accessory that optically records when a vape's LED turns on and for how long. The accessory works without the phone and tells the owner's use apart from guests'. The app will keep the history and help understand usage patterns.

It detects activations. It does not confirm inhalation or measure nicotine, dose or volume, and it is not a medical product.

## Status

| Area | State |
|---|---|
| Domain models and protocol v1 client | Done, tested |
| Local storage | Done, tested |
| Simulated accessory and sync | Done, tested |
| Device tab | Sync, session gap, details, archiving |
| Data control | CSV export and local deletion |
| Welcome screen | Done |
| Summary tab | Metrics, filters, chart and coverage |
| History tab | Events by day, loaded in pages, filters and details |
| Sessions tab | Grouping, adjustable gap and timeline |
| Bluetooth | Waiting for the final hardware and its contract |

The app cannot connect to a real accessory yet. To try it, start the demo from the welcome screen or the Device tab. It uses a simulated accessory and invented data.

## Requirements

- Xcode 27 (built with 27.3), iOS 26 or later. No third-party dependencies.

## Build and test

```bash
xcodebuild test -project app/VapeTracker.xcodeproj -scheme VapeTracker \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.3' \
  -derivedDataPath build/DerivedData
```

This also runs the UI tests, which take a few minutes. To run only the unit tests, add `-only-testing:VapeTrackerTests`.

If `xcodebuild` reports that it requires Xcode, prefix the command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

## Layout

- `app/VapeTracker/Domain`: models, free of UI, storage and transport.
- `app/VapeTracker/Application`: sync, usage reports, export and the storage interface.
- `app/VapeTracker/Infrastructure/Demo`: simulated accessory.
- `app/VapeTracker/Infrastructure/Persistence`: SwiftData storage.
- `app/VapeTracker/Infrastructure/Protocol`: framing, commands, validation and the protocol client.
- `app/VapeTracker/Infrastructure/Transport`: the byte transport interface.
- `app/VapeTracker/App`, `app/VapeTracker/Features`: composition root and SwiftUI views.
- `app/VapeTrackerTests`, `app/VapeTrackerUITests`: unit tests, and UI tests that run against the simulated accessory with a database in memory.
- `firmware/`: [every version of the accessory sketches](firmware/README.md), by board. `VapeTracker_V08` (Arduino Mega 2560) is the source of truth for the protocol.
- `docs/`: [protocol v1](docs/protocol-v1.md) and [decisions](docs/decisions/).

## Privacy

Everything stays on the device: no account, backend, analytics or third-party services. The history leaves the app only if you export it, or as part of the iPhone's own backups. It can be deleted from the Device tab.
