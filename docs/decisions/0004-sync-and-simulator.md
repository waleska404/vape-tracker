# 0004: Sync and simulated accessory

Status: accepted, 2026-12-26

## Sync

- **Recovering means starting again.** Every page is durable once stored, so after a connection failure `SyncCoordinator` reconnects and repeats everything from `API INFO`, up to three times. A lost `SYNC` or `SET` is therefore always followed by reading the clock or configuration, and only resent if it had no effect.
- **BUSY does not reconnect.** The firmware did not execute the request, so the same one is repeated up to three times.
- **ACK comes after the save and may be rejected.** The accessory deletes nothing on an ACK.
- **Setting the clock forces a full reread**, marked in the database before `SYNC` is sent. An interrupted reread starts over from 0; the main cursor does not move back.
- **The clock is corrected only when it is unset or more than 30 seconds off.** Each correction writes a record to the accessory.
- **Work per sync is limited** to 20 pages, or more if the retained history needs it, so constant new events cannot keep a sync running forever.
- **Identity problems stop the sync before anything is stored:** another hardware ID, fewer records than already read, or a known event with different contents. Local history is kept.
- **A reset is not a new generation.** Record IDs keep increasing after it, so keys stay unique. The last known reset ID is kept even after its marker rotates out.
- **`observed` coverage means no sign of loss since the app started following the accessory**, not that the history is complete. `possibleGap` is never cleared.

## Simulated accessory

- `SimulatedAccessory` reimplements the firmware's storage, clock and API answers. `DemoTransport` connects it at byte level, so the demo runs the same code as real hardware will.
- It was compared with the actual firmware, compiled for a computer with a simulated Arduino, using random command sequences: about 10,000 lines of answers were identical. That comparison is not part of the test suite; repeat it if the firmware or the simulator change.
- The demo history depends only on the profile's creation date, so relaunching the app rebuilds the same accessory.
- The database gained a second schema version for the last statistics and configuration read.
