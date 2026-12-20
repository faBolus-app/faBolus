import Foundation

/// A Dexcom sensor type chosen from the phone (SetSensorType), on a pump with no screen of its own, following
/// Tandem's Mobi app's Select Sensor screen. Only the two types that app sends: it never sends FreeStyle Libre 2
/// (2) or none (0).
public enum CGMSensorChoice: Int, Sendable, Hashable, CaseIterable {
    case g6 = 1
    case g7 = 3

    public var name: String {
        switch self {
        case .g6: return "Dexcom G6"
        case .g7: return "Dexcom G7"
        }
    }

    /// The choice for the sensor the pump reports, if it is one of these.
    public init?(_ sensor: PumpCGMSession.Sensor?) {
        switch sensor {
        case .g6: self = .g6
        case .g7: self = .g7
        default: return nil
        }
    }
}

/// The pump's Dexcom feature set (PumpFeaturesV2 with index 4), from which Tandem's Mobi app picks its G6 and G7
/// cards. The bits are counted from the low bit, as Tandem's app and pumpX2 both read them (pumpX2 names G5 1, G6 2,
/// G7 4, auto-calibration 8, graph smoothing off 16). TandemKit has no named accessors for them yet, so they are
/// named here and nowhere else.
public enum DexcomFeatureSet {
    /// The feature set index for the Dexcom bits.
    public static let index = 4
    public static let g6Bit = 0x02
    public static let g7Bit = 0x04

    /// The sensor types a reply offers, in the cards' order: nil for a reply about another feature set, which says
    /// nothing about these.
    public static func choices(replyIndex: Int, bitmask: Int) -> [CGMSensorChoice]? {
        guard replyIndex == index else { return nil }
        return CGMSensorChoice.allCases.filter { choice in
            switch choice {
            case .g6: return bitmask & g6Bit != 0
            case .g7: return bitmask & g7Bit != 0
            }
        }
    }
}

/// Why the pump said no to a sensor type, from byte 1 of SetSensorType's reply, as Tandem's Mobi app numbers it.
public enum CGMSensorTypeRefusal: Int, Sendable, Hashable {
    case sessionRunning = 1
    case invalidType = 2
    case malfunction = 3
    case missingSupportPackage = 4
    case invalidScreenState = 5
    /// Any other code, Tandem's own "unknown" (6) included.
    case unknown = 6

    /// The refusal for a reply's byte 1, `nil` for 0 (taken).
    public init?(code: Int) {
        guard code != 0 else { return nil }
        self = CGMSensorTypeRefusal(rawValue: code) ?? .unknown
    }
}

/// The pump's sensor and session as the CGM status read after a sensor type write reports them.
public struct CGMSensorReadBack: Sendable, Hashable {
    public let sensor: PumpCGMSession.Sensor
    /// A session active or whose start is pending (`true`), stopped or stopping (`false`), or in a state the pump
    /// calls unknown (`nil`).
    public let sessionRunning: Bool?

    public init(sensor: PumpCGMSession.Sensor, sessionRunning: Bool?) {
        self.sensor = sensor
        self.sessionRunning = sessionRunning
    }
}

/// How a sensor type change went: the write's outcome, the pump's reason when it gave one, and the read after it.
public struct CGMSensorTypeChange: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    public let refusal: CGMSensorTypeRefusal?
    /// The sensor and session as the read after the write found them; nil when nothing was sent or that read
    /// didn't come in whole. The words come from this, not from the app's copy, which hears of the read a moment
    /// later.
    public let after: CGMSensorReadBack?
    /// TandemKit wouldn't build the request from the choice, so nothing was sent.
    public let notBuilt: Bool

    public init(
        outcome: PumpWriteOutcome, refusal: CGMSensorTypeRefusal? = nil, after: CGMSensorReadBack? = nil,
        notBuilt: Bool = false
    ) {
        self.outcome = outcome
        self.refusal = refusal
        self.after = after
        self.notBuilt = notBuilt
    }
}

/// Where the screen goes once the pump has taken a sensor type, as Tandem's Mobi app goes on: a G6 to the
/// sensor's controls; a G7 to its pairing code while no session runs, else to the controls.
public enum CGMSensorTypeNext: Sendable, Hashable {
    /// Back to the pump's sensor controls.
    case sensorControls
    /// The G7's pairing code, entered twice.
    case pairG7
    /// The pump calls the session's state unknown, so neither: Tandem's app stops there with an error too.
    case sessionUnknown

    /// After `choice` was taken, with the pump reporting a session running (`true`), none (`false`), or its state
    /// as unknown (`nil`).
    public static func after(_ choice: CGMSensorChoice, sessionRunning: Bool?) -> CGMSensorTypeNext {
        switch (choice, sessionRunning) {
        case (.g6, _): return .sensorControls
        case (.g7, false?): return .pairG7
        case (.g7, true?): return .sensorControls
        case (.g7, nil): return .sessionUnknown
        }
    }
}

/// faBolus's words for the sensor type and for pairing a G7 again with the code the pump holds.
public enum CGMSensorTypeCopy {
    public static let title = "Sensor Type"
    public static let change = "Change Sensor Type"
    public static let choose = "Pick the Dexcom sensor the pump should use. The pump takes it as soon as you tap."
    public static let readingChoices = "Asking the pump which sensors it supports…"
    public static let noChoices =
        "faBolus couldn't read which Dexcom sensors the pump supports, so it offers none. Make sure the pump is "
        + "connected and close by, then open this screen again."
    public static let footer = "The sensor type can be changed while no sensor session is running."
    public static let sending = "Sending to the pump…"

    public static func taken(_ sensor: PumpCGMSession.Sensor) -> String {
        guard let choice = CGMSensorChoice(sensor) else { return "The pump took the sensor type." }
        return "The pump now reads a \(choice.name)."
    }
    public static let notSentChoice = "faBolus couldn't build that sensor type for the pump, so nothing was sent."
    public static let notSentBusy =
        "faBolus didn't send it: the pump is out of reach, a sensor session is running or starting, the pump "
        + "didn't say whether one is, or a bolus or another sensor change is under way. Try again once it's done."
    public static let notChangedTitle = "Sensor type not changed"
    public static func notChanged(_ refusal: CGMSensorTypeRefusal?) -> String {
        switch refusal {
        case .sessionRunning:
            return "A sensor session is running on the pump. Stop it first, then pick the sensor type."
        case .invalidType, .missingSupportPackage:
            return "The pump's CGM software couldn't set up that sensor. Tandem's support can help. Insulin keeps "
                + "going as it was."
        case .malfunction:
            return "The pump reports a malfunction, so it can't take a sensor. The Alerts tab has its details."
        case .invalidScreenState, .unknown, nil:
            return "The pump couldn't take the sensor type just now. Make sure it's connected and close by, then "
                + "try again."
        }
    }
    public static let unconfirmed =
        "faBolus couldn't confirm the pump took it. The sensor shown is the one the pump last reported."
    public static let sessionUnknown =
        "The pump didn't say whether a sensor session is running, so faBolus can't open pairing. Try again in a "
        + "moment."

    public static let rejoinG7 = "Rejoin G7"
    public static let rejoinG7Footer =
        "The pump still holds the pairing code of the last G7 it paired with, so that sensor can be paired again "
        + "without typing its code."
    public static let storedCode = "Code held by the pump"
    public static let rejoinSend = "Pair"
    public static let rejoinExplanation =
        "faBolus sends the pump the code it already holds. If that isn't the code on this sensor's applicator, "
        + "cancel and pair the sensor from the pump's CGM controls instead."
    public static let rejoinNotOffered =
        "The pump isn't holding a G7 pairing code faBolus can use just now, so nothing was sent."
}
