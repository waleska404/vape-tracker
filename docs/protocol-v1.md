# Accessory protocol v1

Describes firmware V0.8 as implemented in [`VapeTracker_V08.ino`](../firmware/arduino-mega/VapeTracker_V08/VapeTracker_V08.ino). If they disagree, the firmware wins.

## Transport

- Serial, 9600 baud. Commands are ASCII lines ending in LF or CR, at most 79 characters.
- Answers are one JSON object per line, ending in CR LF, mixed with human-readable logs that never start with `{`.
- There is no request ID. Commands run sequentially.
- No Bluetooth contract exists yet.

## Commands

| Command | Answer | Limits |
|---|---|---|
| `API INFO` | `info` | |
| `API STATS` | `stats` | |
| `API CLOCK` | `clock` | |
| `API CONFIG` | `config` | |
| `API EVENTS <after> <limit>` | 0 to 5 `event`, then `events_end` | `after` is exclusive; limit 1–5 |
| `API ACK <cursor>` | `ack` | Informational, deletes nothing |
| `API SYNC <seconds>` | `sync` | 10-digit Unix seconds, 2020–2099 |
| `API SET SESSION_GAP_MS <ms>` | `config` | 30000–3600000, persistent |

The console also accepts `RESET YES`, which clears the visible history. The app has no way to express it.

## Errors

`{"type":"error","code":"…"}` ends the request.

| Code | Cause |
|---|---|
| `BUSY` | An activation is in progress. Checked before anything else, for every API command |
| `INVALID_ARGUMENT` | Malformed or out-of-range `EVENTS` or `SET` argument |
| `CURSOR_AHEAD` | `EVENTS` cursor beyond the last record |
| `INVALID_CURSOR` | Malformed `ACK` cursor, or beyond the last record |
| `INVALID_EPOCH` | `SYNC` value out of range or not 10 digits |
| `STORAGE_ERROR` | `SYNC` or `SET` could not be saved |
| `UNKNOWN_COMMAND` | Unknown `API` command |

A line that is too long, or that does not start with `API `, is answered with plain text only, so the client sees a timeout.

## Behavior worth knowing

- `unix_utc` is in seconds with exactly three decimals. The app stores rounded milliseconds.
- Event IDs have legitimate gaps: clock anchors, resets and storage migrations use the same sequence. A gap is not a lost event.
- `last_record_id` counts those markers too, so it is not an event cursor.
- `start_ms` is null when a `SYNCED` event's clock anchor has rotated out of storage. `UNKNOWN` and `BACKFILLED` events always have it.
- `UNKNOWN` events become `BACKFILLED` after a later `SYNC` in the same power-on, and can return to `UNKNOWN` once that anchor rotates out.
- Every `SYNC` writes a record. Do not resend one without checking `API CLOCK` first.
- `SET` with the current value succeeds without writing.
- `cursor_before_retained` is always false for cursor 0, and after a reset leaves no events. False is not proof of full coverage.
- `reset_id` is null when no reset marker is retained, which does not mean there was never a reset.
- `boot_id` repeats if the previous power-on wrote no record.
- Storage has 99 slots. The oldest records are overwritten when it fills up.
