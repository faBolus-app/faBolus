import Foundation

/// The pump's own CGM alerts, set from the phone on a pump with no screen of its own, following Tandem's Mobi app's
/// CGM Alerts screens: high and low glucose, rise and fall, and out of range. The pump raises these from the
/// readings it gets from the sensor, and the phone's notification for each is the pump's alert, mirrored under "CGM
/// alerts & errors": apart from the backup CGM's urgent low, faBolus has no glucose alert of its own, so one turned
/// off here is off on the phone too. The ranges and choices are the app's; the pump enforces its own as well. None
/// of these changes delivery.
public enum PumpCGMAlertRules {
    /// The repeat times Tandem's Mobi app offers, minutes, 0 for never. The pump's own list also has 90, which the
    /// app never offers, so faBolus doesn't either. A 90 the pump already holds is shown as 90 and kept, where
    /// Tandem's app shows it as an hour: picking an hour from it is a change, sent marked.
    public static let repeatChoices = [0, 15, 30, 60, 120, 180, 240, 300]
    /// The rates Tandem's Mobi app offers for the rise and fall alerts, mg/dL a minute.
    public static let rateChoices = [2, 3]
    /// The out-of-range alert's waits, minutes.
    public static let outOfRangeMinutesRange: ClosedRange<Int> = 20...200
    /// The wait the out-of-range screen starts at before a read, as Tandem's Mobi app starts it.
    public static let defaultOutOfRangeMinutes = 20
}

/// The high or low glucose alert. The raw values are the alert type Tandem's Mobi app sends (byte 4 of
/// CGMHighLowAlert).
public enum PumpCGMGlucoseAlertKind: Int, Sendable, Hashable, CaseIterable {
    case high = 0
    case low = 1

    /// The levels Tandem's Mobi app takes, mg/dL, every whole value.
    public var thresholdRange: ClosedRange<Int> {
        switch self {
        case .high: return 120...400
        case .low: return 60...100
        }
    }

    /// The level the screen starts at before a read, as Tandem's Mobi app falls back to it.
    public var defaultMgdl: Int {
        switch self {
        case .high: return 200
        case .low: return 80
        }
    }
}

/// The rise or fall alert. The raw values are the alert type Tandem's Mobi app sends (byte 0 of CGMRiseFallAlert).
public enum PumpCGMRateAlertKind: Int, Sendable, Hashable, CaseIterable {
    case rise = 0
    case fall = 1
}

/// One of the pump's high and low glucose alerts as it last reported it (CGMGlucoseAlertSettings, op 91).
public struct PumpCGMGlucoseAlert: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var thresholdMgdl: Int
    /// Minutes before the pump alerts again while glucose stays past the level; 0 for never.
    public var repeatMinutes: Int

    public init(enabled: Bool, thresholdMgdl: Int, repeatMinutes: Int) {
        self.enabled = enabled
        self.thresholdMgdl = thresholdMgdl
        self.repeatMinutes = repeatMinutes
    }
}

/// The pump's high and low glucose alerts, read together.
public struct PumpCGMGlucoseAlerts: Sendable, Hashable, Codable {
    public var high: PumpCGMGlucoseAlert
    public var low: PumpCGMGlucoseAlert

    public init(high: PumpCGMGlucoseAlert, low: PumpCGMGlucoseAlert) {
        self.high = high
        self.low = low
    }

    public func alert(_ kind: PumpCGMGlucoseAlertKind) -> PumpCGMGlucoseAlert {
        switch kind {
        case .high: return high
        case .low: return low
        }
    }
}

/// One of the pump's rise and fall alerts as it last reported it (CGMRateAlertSettings, op 93).
public struct PumpCGMRateAlert: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var mgdlPerMinute: Int

    public init(enabled: Bool, mgdlPerMinute: Int) {
        self.enabled = enabled
        self.mgdlPerMinute = mgdlPerMinute
    }
}

/// The pump's rise and fall alerts, read together.
public struct PumpCGMRateAlerts: Sendable, Hashable, Codable {
    public var rise: PumpCGMRateAlert
    public var fall: PumpCGMRateAlert

    public init(rise: PumpCGMRateAlert, fall: PumpCGMRateAlert) {
        self.rise = rise
        self.fall = fall
    }

    public func alert(_ kind: PumpCGMRateAlertKind) -> PumpCGMRateAlert {
        switch kind {
        case .rise: return rise
        case .fall: return fall
        }
    }
}

/// The pump's out-of-range alert as it last reported it (CGMOORAlertSettings, op 95): it alerts when no reading has
/// come from the sensor for this long.
public struct PumpCGMOutOfRangeAlert: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var minutes: Int

    public init(enabled: Bool, minutes: Int) {
        self.enabled = enabled
        self.minutes = minutes
    }
}

/// A high or low glucose alert to be saved (CGMHighLowAlert), with the mask of the fields that changed from the
/// pump's last report, as Tandem's Mobi app marks them.
public struct PumpCGMGlucoseAlertChange: Sendable, Hashable {
    public let kind: PumpCGMGlucoseAlertKind
    public let enabled: Bool
    public let thresholdMgdl: Int
    public let repeatMinutes: Int
    /// Bit 0 on or off, bit 1 the level, bit 2 the repeat.
    public let changes: Int

    /// Nil for a value Tandem's Mobi app wouldn't offer, or when nothing changed. Marks what differs from `current`
    /// (everything when the alerts haven't been read). A level or repeat the pump already holds may go back
    /// unchanged even off Tandem's list, unmarked, so a change to another field never moves it.
    public init?(
        kind: PumpCGMGlucoseAlertKind, enabled: Bool, thresholdMgdl: Int, repeatMinutes: Int,
        current: PumpCGMGlucoseAlerts?
    ) {
        let read = current?.alert(kind)
        var changes = 0
        if read?.enabled != enabled { changes |= 0x01 }
        if read?.thresholdMgdl != thresholdMgdl {
            guard kind.thresholdRange.contains(thresholdMgdl) else { return nil }
            changes |= 0x02
        }
        if read?.repeatMinutes != repeatMinutes {
            guard PumpCGMAlertRules.repeatChoices.contains(repeatMinutes) else { return nil }
            changes |= 0x04
        }
        guard changes != 0 else { return nil }
        self.kind = kind
        self.enabled = enabled
        self.thresholdMgdl = thresholdMgdl
        self.repeatMinutes = repeatMinutes
        self.changes = changes
    }
}

/// A rise or fall alert to be saved (CGMRiseFallAlert), with the mask of what changed.
public struct PumpCGMRateAlertChange: Sendable, Hashable {
    public let kind: PumpCGMRateAlertKind
    public let enabled: Bool
    public let mgdlPerMinute: Int
    /// Bit 0 on or off, bit 1 the rate.
    public let changes: Int

    /// Nil for a rate Tandem's Mobi app wouldn't offer, or when nothing changed. A rate the pump already holds may go
    /// back unchanged, unmarked.
    public init?(kind: PumpCGMRateAlertKind, enabled: Bool, mgdlPerMinute: Int, current: PumpCGMRateAlerts?) {
        let read = current?.alert(kind)
        var changes = 0
        if read?.enabled != enabled { changes |= 0x01 }
        if read?.mgdlPerMinute != mgdlPerMinute {
            guard PumpCGMAlertRules.rateChoices.contains(mgdlPerMinute) else { return nil }
            changes |= 0x02
        }
        guard changes != 0 else { return nil }
        self.kind = kind
        self.enabled = enabled
        self.mgdlPerMinute = mgdlPerMinute
        self.changes = changes
    }
}

/// The out-of-range alert to be saved (CGMOutOfRangeAlert), with the mask of what changed.
public struct PumpCGMOutOfRangeChange: Sendable, Hashable {
    public let enabled: Bool
    public let minutes: Int
    /// Bit 0 on or off, bit 1 the wait.
    public let changes: Int

    /// Nil for a wait Tandem's Mobi app wouldn't offer, or when nothing changed. A wait the pump already holds may
    /// go back unchanged, unmarked.
    public init?(enabled: Bool, minutes: Int, current: PumpCGMOutOfRangeAlert?) {
        var changes = 0
        if current?.enabled != enabled { changes |= 0x01 }
        if current?.minutes != minutes {
            guard PumpCGMAlertRules.outOfRangeMinutesRange.contains(minutes) else { return nil }
            changes |= 0x02
        }
        guard changes != 0 else { return nil }
        self.enabled = enabled
        self.minutes = minutes
        self.changes = changes
    }

    /// The change turns the alert off, which the user is asked about first, as Tandem's Mobi app asks: with it off,
    /// nothing says the sensor's readings have stopped reaching the pump.
    public var turnsOff: Bool { !enabled && changes & 0x01 != 0 }
}

/// faBolus's words for the pump's CGM alerts. They are the pump's own, raised by the pump from the sensor's
/// readings; the phone shows them as the pump raises them.
public enum PumpCGMAlertsCopy {
    public static let title = "Pump CGM alerts"
    /// The notification switch these arrive under, by its own label, so the words follow it.
    private static let cgmSwitch = "\"\(NotificationBroker.Category.pumpCgmAlert.label)\""
    public static let footer =
        "The pump raises these alerts from your sensor's readings, and faBolus shows them on this phone as "
        + "\(cgmSwitch) notifications. faBolus has no high, low, rate or no-readings alert of its own: turn one off "
        + "here and neither the pump nor this phone alerts you for it. (A backup CGM's urgent low sounds only while "
        + "the pump's own sensor readings aren't coming in.) Whether they reach this "
        + "phone is set in Settings > Alerts & sounds > Notifications, where \(cgmSwitch) or \"faBolus alerts\" turned off keeps "
        + "them from it."
    public static let save = "Save"
    public static let notRead = "Not read yet"
    public static let off = "Off"
    public static let never = "Never"

    public static func glucoseTitle(_ kind: PumpCGMGlucoseAlertKind) -> String {
        kind == .high ? "High glucose" : "Low glucose"
    }
    public static func glucoseThresholdLabel(_ kind: PumpCGMGlucoseAlertKind) -> String {
        kind == .high ? "Alert over" : "Alert under"
    }
    public static let repeatLabel = "Alert again after"
    public static func repeatText(_ minutes: Int) -> String {
        minutes == 0 ? never : formatDuration(TimeInterval(minutes * 60))
    }
    public static func glucoseFooter(_ kind: PumpCGMGlucoseAlertKind) -> String {
        kind == .high
            ? "The pump alerts when your sensor glucose goes over this level, and again after the time set while it "
                + "stays over."
            : "The pump alerts when your sensor glucose goes under this level, and again after the time set while it "
                + "stays under."
    }
    public static func glucoseSummary(enabled: Bool, threshold: String, repeatMinutes: Int) -> String {
        guard enabled else { return off }
        return repeatMinutes == 0 ? threshold : "\(threshold), again after \(repeatText(repeatMinutes))"
    }

    public static func rateTitle(_ kind: PumpCGMRateAlertKind) -> String {
        kind == .rise ? "Rising fast" : "Falling fast"
    }
    public static let rateLabel = "At least"
    /// In the user's glucose unit, as each glucose level on these screens.
    public static func rateText(_ mgdlPerMinute: Int, unit: GlucoseUnit) -> String {
        "\(unit.format(mgdl: mgdlPerMinute)) mg/dL a minute"
    }
    public static func rateFooter(_ kind: PumpCGMRateAlertKind) -> String {
        kind == .rise
            ? "The pump alerts when your sensor glucose climbs at least this fast."
            : "The pump alerts when your sensor glucose drops at least this fast."
    }
    public static func rateSummary(enabled: Bool, mgdlPerMinute: Int, unit: GlucoseUnit) -> String {
        enabled ? rateText(mgdlPerMinute, unit: unit) : off
    }

    public static let outOfRangeTitle = "No sensor readings"
    public static let outOfRangeLabel = "Alert when none for"
    public static let outOfRangeFooter =
        "The pump alerts when it has had no reading from your sensor for this long, as when the sensor is out of "
        + "range."
    public static func outOfRangeSummary(enabled: Bool, minutes: Int) -> String {
        enabled ? formatDuration(TimeInterval(minutes * 60)) : off
    }
    public static let outOfRangeOffQuestion = "Turn off the no sensor readings alert?"
    public static let outOfRangeOffDetail =
        "With it off, the pump won't tell you when readings stop reaching it, so you may not know when Control-IQ "
        + "or your sensor glucose isn't available. This phone won't notify you either: faBolus's own CGM data lost "
        + "notice shows only in the app."
    public static let turnOff = "Turn off"
    public static let keepOn = "Keep on"
    public static let notSentNotConfirmed =
        "Nothing was sent: the no sensor readings alert goes off only once you say yes to turning it off."

    public static let saved = "The pump took the new alert setting."
    public static let notSaved = "The pump didn't take the alert setting."
    public static let unconfirmed = "The pump didn't answer. faBolus is reading it again to see what it has."
}
