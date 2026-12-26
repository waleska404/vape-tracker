# 0006: Sessions and history

Status: accepted, 2026-12-26

- **Sessions are calculated from the events, never stored.** They depend on the chosen gap and on data that may still arrive.
- **They follow the firmware's rules.** Events are taken in ID order. A new session starts when the accessory restarts, the user changes, or the gap reaches the limit or cannot be known.
- **The gap goes from the end of one puff to the start of the next.** Uptime comes first, because clock corrections do not affect it, and its 32-bit wrap is handled. Dates are used only when uptime is not comparable.
- **Sessions are built before filtering by user.** Otherwise two personal sessions separated by a guest would become one.
- **A session belongs to the day in which it starts**, whole. Sessions without a date appear only in the whole history.
- **The gap can be changed in the app** without changing the accessory. By default the app uses the accessory's own value.
- **"Possibly incomplete"** marks a session when its generation may have lost events and there is an ID jump next to it, or when it begins the stored history and earlier IDs are missing. An ID jump alone is not a loss: clock anchors also use IDs.
- **Period filters hide events without a date**, and the history says how many are hidden.

The grouping was compared once with the session and gap columns of the firmware's own export, using the sketch compiled on a Mac with a simulated Arduino: 9,091 puffs, 5,790 sessions, no differences. That comparison is not part of the repository, and nothing here has been tested on the physical accessory.
