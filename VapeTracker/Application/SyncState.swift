import Foundation

/// What a running sync is doing.
enum SyncPhase: Sendable, Hashable {
    case connecting
    case identifying
    case checkingClock
    case synchronizingClock
    /// `expected` is nil unless the whole retained history is being read.
    case downloading(received: Int, expected: Int?)
    case finishing
    /// The accessory is recording an activation.
    case waitingBusy
    case waitingToReconnect
}

struct SyncReport: Sendable, Hashable {
    var insertedCount = 0
    var enrichedCount = 0
    var dateConflictIDs: Set<Int64> = []
    /// The accessory's clock could not be set. New events will have no date for now.
    var isClockUnsynced = false
    /// The work limit was reached first; another sync continues from here.
    var hasMore = false
}

/// Why the accessory cannot be the one the stored history came from.
enum IdentityConflict: Sendable, Hashable {
    case differentHardware
    /// It has fewer records than the app already read.
    case cursorAhead
    /// A known event came back with different contents.
    case differentEvent
}

/// Pages stored before a failure are kept, and the next sync continues from them.
enum SyncFailure: Error, Sendable, Hashable {
    case alreadyRunning
    case cancelled
    case connectionLost
    case unreliableData
    case deviceBusy
    case unsupportedProtocol(Int)
    case unsupportedCommand
    case device(DeviceErrorCode)
    case identityConflict(IdentityConflict)
    case storage

    /// Trying again over a new connection may help.
    var isTransient: Bool { self == .connectionLost || self == .unreliableData }

    init(_ error: any Error) {
        self = switch error {
        case let failure as SyncFailure: failure
        case is CancellationError: .cancelled
        case is EventConflict: .identityConflict(.differentEvent)
        case let error as ProtocolError: Self(error)
        default: .storage
        }
    }

    private init(_ error: ProtocolError) {
        self = switch error {
        case .cancelled: .cancelled
        case .device(.busy): .deviceBusy
        case .device(.cursorAhead): .identityConflict(.cursorAhead)
        case .device(.unknownCommand): .unsupportedCommand
        case .device(let code): .device(code)
        case .invalidArgument: .device(.invalidArgument)
        case .unsupportedProtocolVersion(let version): .unsupportedProtocol(version)
        case .notConnected, .alreadyConnected, .requestInFlight, .timedOut, .disconnected: .connectionLost
        case .lineTooLong, .invalidEncoding, .malformedMessage, .inconsistentData, .unexpectedResponse:
            .unreliableData
        }
    }
}
