# 0002: Protocol client

Status: accepted, 2026-12-26

Protocol v1 has no request ID, so answers can only be matched by order.

- **One request at a time.** A second one fails with `requestInFlight` instead of queueing; sync is a single sequential task and should never need a queue.
- **Doubt closes the connection.** After a timeout, cancellation, corrupt line, unexpected message or inconsistent page, the client disconnects and the caller must connect again. A late answer can then never be taken for the answer to a newer request. Errors reported by the firmware keep the connection open.
- **No retries in the client.** Whether a retry is safe depends on the command, so that policy belongs to sync.
- **Strict on known fields, tolerant of new ones.** Missing fields, out-of-range values and contradictions are rejected. Extra fields and unknown message types are ignored.
- **Invalid states are not representable.** `EventTime` ties a date to its quality, so an undated event cannot carry a date.
