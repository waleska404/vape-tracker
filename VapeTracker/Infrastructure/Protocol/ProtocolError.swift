import Foundation

/// Error codes sent by the firmware.
enum DeviceErrorCode: Sendable, Hashable {
    case busy
    case invalidArgument
    case cursorAhead
    case invalidCursor
    case invalidEpoch
    case storageError
    case unknownCommand
    case other(String)

    init(rawCode: String) {
        self = switch rawCode {
        case "BUSY": .busy
        case "INVALID_ARGUMENT": .invalidArgument
        case "CURSOR_AHEAD": .cursorAhead
        case "INVALID_CURSOR": .invalidCursor
        case "INVALID_EPOCH": .invalidEpoch
        case "STORAGE_ERROR": .storageError
        case "UNKNOWN_COMMAND": .unknownCommand
        default: .other(rawCode)
        }
    }
}

enum ProtocolError: Error, Sendable, Hashable {
    /// The firmware rejected the request.
    case device(DeviceErrorCode)

    // Rejected locally, nothing was sent.
    case invalidArgument
    case notConnected
    case alreadyConnected
    case requestInFlight

    // The accessory answered something the app cannot trust.
    case unsupportedProtocolVersion(Int)
    case lineTooLong
    case invalidEncoding
    case malformedMessage
    /// Well-formed message whose fields contradict each other or the request.
    case inconsistentData(String)
    case unexpectedResponse

    // The connection failed before an answer arrived.
    case timedOut
    case cancelled
    case disconnected
}
