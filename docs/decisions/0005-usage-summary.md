# 0005: Usage summary

Status: accepted, 2026-12-26

- **A puff belongs to the local day and hour in which it starts.** Days and hours come from the calendar, so clock changes give 23 or 25 hourly bars.
- **Events without a date count only in the whole history**, never in a period or a chart. The import date is never used instead. Their number is always shown.
- **Reconstructed dates count as dates**, and how many there are is shown.
- **Empty days before the first dated event are explained**, because no data does not mean no use.
- **Personal use is the default filter.** Guests are only included on request.
- **The summary covers every generation of the profile**, archived ones included.
- **No comparison with earlier periods.** It would only be fair with comparable coverage, which cannot be established reliably yet.
- **Whole-history charts group by day, week or month** depending on their length (up to 31 days, up to 182 days, longer).
- **Chart colors** for personal and guest use were checked for contrast and color blindness in light and dark mode. Exact values are also available as a list.
- **One shared `DeviceModel`**, so that two tabs cannot start separate syncs.

## Performance

Measured once in the simulator (debug build, iOS 26.5 and 18.2). Reports are built off the main thread.

| Stored events | Up to 30 days | Whole history |
|---|---|---|
| 10,000 | 0.01–0.2 s | 0.2–0.5 s |
| 100,000 | 0.04–0.3 s | 2–6 s |

If histories that large become real, store daily totals instead of reading every event.
