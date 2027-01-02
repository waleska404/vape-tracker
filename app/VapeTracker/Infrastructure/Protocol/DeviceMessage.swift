import Foundation

/// One decoded line from the accessory.
enum DeviceMessage: Sendable, Hashable {
    case info(DeviceInfo)
    case stats(DeviceStats)
    case clock(DeviceClock)
    case config(DeviceConfiguration)
    case event(PuffRecord)
    case eventsEnd(EventsEnd)
    case acknowledgement(CursorAcknowledgement)
    case clockSynchronized(epochSeconds: Int64)
    case error(DeviceErrorCode)
    /// A message type this version does not know. It never completes a request.
    case unknown(type: String)
}

/// Trailer of an `EVENTS` page.
struct EventsEnd: Sendable, Hashable {
    let returned: Int
    let nextCursor: Int64
    let hasMore: Bool
    let bounds: HistoryBounds
    let isCursorBeforeRetained: Bool

    /// Joins the trailer with the rows received before it, checking that the page is
    /// complete and makes progress from `cursor`.
    func page(records: [PuffRecord], after cursor: Int64, limit: Int) throws(ProtocolError) -> EventPage {
        guard returned == records.count, returned <= limit else {
            throw .inconsistentData("returned does not match the rows received")
        }
        var previousID = cursor
        for record in records {
            guard record.eventID > previousID else {
                throw .inconsistentData("event IDs are not increasing")
            }
            previousID = record.eventID
        }
        guard nextCursor == previousID else {
            throw .inconsistentData("next_after is not the last event")
        }
        guard !hasMore || !records.isEmpty else {
            throw .inconsistentData("has_more without progress")
        }
        if let first = records.first, let last = records.last {
            guard let oldest = bounds.oldestEventID, let newest = bounds.newestEventID,
                  oldest <= first.eventID, newest >= last.eventID
            else {
                throw .inconsistentData("rows outside the retained bounds")
            }
        }
        return EventPage(
            records: records,
            nextCursor: nextCursor,
            hasMore: hasMore,
            bounds: bounds,
            isCursorBeforeRetained: isCursorBeforeRetained
        )
    }
}
