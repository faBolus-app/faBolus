import Foundation

/// One line of the CGM details screen: what it is, and the pump's value for it.
public struct CGMInfoRow: Sendable, Hashable, Identifiable {
    public let label: String
    public let value: String
    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// faBolus's words for the CGM details screen. Its rows are the sensor and transmitter details faBolus already reads
/// from the pump; nothing is shown that the pump hasn't reported.
public enum CGMInfoCopy {
    public static let title = "CGM details"
    public static let sensor = "Sensor"
    public static let session = "Session"
    public static let warmUp = "Warm-up"
    public static let started = "Started"
    public static let timeLeft = "Time left"
    public static let lastCalibration = "Last calibration"
    public static let transmitterID = "Transmitter ID"
    public static let transmitterBattery = "Transmitter battery"
    public static let footer = "As the pump last reported them."
    public static let none = "Nothing read from the pump yet."

    public static func sensorName(_ sensor: PumpCGMSession.Sensor?) -> String {
        switch sensor {
        case .g6: return "Dexcom G6"
        case .g7: return "Dexcom G7"
        case .libre2: return "Libre 2"
        case .some(.none): return "None"
        case .unknown(let id): return "Type \(id)"
        case nil: return "Not read yet"
        }
    }

    /// The session as the pump reports it: running as `PumpState.cgmSessionRunning` counts it (active, or its
    /// start pending), told apart by whether it is active. A stop pending counts as stopped, as Tandem's Mobi app
    /// counts it.
    public static func sessionState(running: Bool, active: Bool?) -> String {
        guard running else { return "Stopped" }
        return active == false ? "Starting" : "Running"
    }

    /// The warm-up's time left, rounded up to the minute: "25 min left".
    public static func warmUpLeft(seconds: TimeInterval) -> String {
        "\(max(1, Int((seconds / 60).rounded(.up)))) min left"
    }
}

/// faBolus's words for the CGM history screen.
public enum CGMHistoryCopy {
    public static let title = "CGM history"
    public static let all = "All CGM events"
    public static let empty = "No CGM events yet"
    public static let emptyDetail =
        "The pump's CGM alerts, sensor sessions and calibrations appear here as its history loads."

    public static func categoryName(_ category: HistoryEvent.Category) -> String {
        switch category {
        case .cgmAlert: return "Alerts"
        case .cgmSession: return "Sessions"
        case .cgmCalibration: return "Calibrations"
        default: return category.rawValue.capitalized
        }
    }
}
