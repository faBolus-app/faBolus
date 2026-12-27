import Foundation
import RemoteProtocol
import faBolusCore

/// A value in a few characters, the same on every remote.
public enum ValueText {
    public static let unknown = "--"

    /// A reading past what the CGM measures is said as that: its number is only the edge.
    public static func number(_ reading: PumpGlucose) -> String {
        switch reading.outOfRange {
        case .low: return "LOW"
        case .high: return "HIGH"
        case nil: return "\(reading.mgdl)"
        }
    }

    public static func age(_ at: Date, _ now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(at))) / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes < 24 * 60 ? "\(minutes / 60) h" : "\(minutes / (24 * 60)) d"
    }

    public static func basal(_ state: BasalDeliveryState) -> String {
        switch state {
        case .active(let rate), .tempRate(let rate, _): return String(format: "%.2f U/hr", rate)
        case .suspended: return "Suspended"
        case .basalIQSuspended: return "Basal-IQ off"
        }
    }
}

extension SeverityToken {
    /// How serious, for putting the worst first.
    public var rank: Int {
        switch self {
        case .info: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }
}
