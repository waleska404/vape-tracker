import Foundation

/// Invented NDJSON output with the shape of a real V0.8 capture: two power-ons, the
/// first never synchronized, and IDs 7 and 12 taken by clock anchors.
/// Keep it invented: usage records are personal data and do not belong in the repository.
enum SampleCapture {
    static let info = #"{"type":"info","protocol":1,"firmware":"0.8","device_id":null,"board":"ARDUINO_MEGA_2560","boot_id":4,"clock_synced":true,"record_slots":99,"events_retained":9,"oldest_id":2,"newest_id":11,"reset_id":null,"last_record_id":12,"max_page":5}"#
    static let stats = #"{"type":"stats","personal_puffs":5,"guest_puffs":4,"personal_duration_ms":8250,"guest_duration_ms":9350,"guest_mode":false}"#
    static let clock = #"{"type":"clock","synced":true,"unix_utc":1741601400.255}"#
    static let clockUnsynced = #"{"type":"clock","synced":false,"unix_utc":null}"#
    static let config = #"{"type":"config","session_gap_ms":600000,"min_session_gap_ms":30000,"max_session_gap_ms":3600000}"#
    static let ack = #"{"type":"ack","received_after":11,"acknowledged_after":11,"persistent":false}"#
    static let sync = #"{"type":"sync","ok":true,"unix_utc":1741601400,"refresh_history":true}"#

    static let firstPage = [
        #"{"type":"event","id":2,"boot_id":2,"start_ms":20000,"unix_utc":null,"time_quality":"UNKNOWN","duration_ms":1500,"user":"PERSONAL"}"#,
        #"{"type":"event","id":3,"boot_id":2,"start_ms":30250,"unix_utc":null,"time_quality":"UNKNOWN","duration_ms":2100,"user":"PERSONAL"}"#,
        #"{"type":"event","id":4,"boot_id":2,"start_ms":45000,"unix_utc":null,"time_quality":"UNKNOWN","duration_ms":900,"user":"PERSONAL"}"#,
        #"{"type":"event","id":5,"boot_id":2,"start_ms":70000,"unix_utc":null,"time_quality":"UNKNOWN","duration_ms":3000,"user":"GUEST"}"#,
        #"{"type":"event","id":6,"boot_id":2,"start_ms":82000,"unix_utc":null,"time_quality":"UNKNOWN","duration_ms":2500,"user":"GUEST"}"#,
        #"{"type":"events_end","returned":5,"next_after":6,"has_more":true,"oldest_id":2,"newest_id":11,"reset_id":null,"cursor_before_retained":false}"#,
    ]
    static let secondPage = [
        #"{"type":"event","id":8,"boot_id":3,"start_ms":100000,"unix_utc":1741600800.125,"time_quality":"SYNCED","duration_ms":2000,"user":"PERSONAL"}"#,
        #"{"type":"event","id":9,"boot_id":3,"start_ms":115500,"unix_utc":1741600815.625,"time_quality":"SYNCED","duration_ms":1750,"user":"PERSONAL"}"#,
        #"{"type":"event","id":10,"boot_id":3,"start_ms":145020,"unix_utc":1741600845.145,"time_quality":"SYNCED","duration_ms":1600,"user":"GUEST"}"#,
        #"{"type":"event","id":11,"boot_id":3,"start_ms":152003,"unix_utc":1741600852.128,"time_quality":"SYNCED","duration_ms":2250,"user":"GUEST"}"#,
        #"{"type":"events_end","returned":4,"next_after":11,"has_more":false,"oldest_id":2,"newest_id":11,"reset_id":null,"cursor_before_retained":false}"#,
    ]
    static let emptyPage = #"{"type":"events_end","returned":0,"next_after":11,"has_more":false,"oldest_id":2,"newest_id":11,"reset_id":null,"cursor_before_retained":false}"#

    static func error(_ code: String) -> String { #"{"type":"error","code":"\#(code)"}"# }

    /// Answers of the accessory to each command, without line terminators.
    static func respond(to command: String) -> [String] {
        switch command {
        case "API INFO": [info]
        case "API STATS": [stats]
        case "API CLOCK": [clock]
        case "API CONFIG", "API SET SESSION_GAP_MS 600000": [config]
        case "API EVENTS 0 5": firstPage
        case "API EVENTS 6 5": secondPage
        case "API EVENTS 11 5": [emptyPage]
        case "API ACK 11": [ack]
        case "API SYNC 1741601400": [sync]
        default: [error("UNKNOWN_COMMAND")]
        }
    }
}

extension [String] {
    /// The lines as the firmware prints them, terminated with CR LF.
    var wireData: Data { Data(map { $0 + "\r\n" }.joined().utf8) }
}
