// The `basalDeliveryState` and `bolusState` names and their `active`/`suspended`/`noBolus`/`inProgress`
// cases are adapted from LoopKit's PumpManagerStatus (LoopKit/LoopKit `a5beee96`,
// DeviceManager/PumpManagerStatus.swift), Copyright © 2018 LoopKit Authors, MIT License.

import Foundation

/// The phone's link to the pump.
public enum PumpLinkState: String, Sendable, Hashable, Codable {
    case disconnected
    case scanning
    case connecting
    /// Connected, not yet authenticated. Nothing is trusted and nothing is written.
    case authenticating
    /// Connected and authenticated.
    case connected

    public var isConnected: Bool { self == .connected }
}

/// The pump's own CGM reading.
public struct PumpGlucose: Sendable, Hashable, Codable {
    public var mgdl: Int
    /// The trend the source reported, or `nil` when it reported none. Never inferred.
    public var trend: GlucoseTrend?
    /// The pump marked the reading LOW or HIGH: the sensor is beyond its range, so the number is only its
    /// edge, not the glucose. `nil` for a reading in range.
    public var outOfRange: GlucoseOutOfRange?
    public init(mgdl: Int, trend: GlucoseTrend?, outOfRange: GlucoseOutOfRange? = nil) {
        self.mgdl = mgdl
        self.trend = trend
        self.outOfRange = outOfRange
    }
}

public enum GlucoseOutOfRange: String, Sendable, Hashable, Codable {
    case low, high
}

/// The CGM state the pump's home screen shows. Only `noError` shows the reading; the others replace it.
public enum PumpCGMState: Sendable, Hashable, Codable {
    case noError
    case warmingUp, calibrate, calibrationError
    case replaceSensor, sensorFailed, replaceTransmitter, restartSensor
    /// The CGM is out of range of the pump.
    case outOfRange
    /// No reading to show (the pump's "---").
    case noReading
    /// The sensor is below or above the range it can measure.
    case low, high
    /// An icon faBolus doesn't know, by its id.
    case unknown(Int)
}

/// What the pump's home screen shows for its CGM besides the number.
public struct PumpCGMDisplay: Sendable, Hashable, Codable {
    public var state: PumpCGMState
    /// The trend icon is a Libre Check BG icon: the reading may not be accurate.
    public var checkBG: Bool
    public init(state: PumpCGMState, checkBG: Bool) {
        self.state = state
        self.checkBG = checkBG
    }
}

/// Why the pump says its own CGM reading shouldn't correct a dose by itself. The dose can still be for
/// carbs only, or correct from a BG the user types.
public enum PumpGlucoseCaution: Sendable, Hashable {
    /// The reading is LOW or HIGH.
    case outOfRange(GlucoseOutOfRange)
    /// The pump shows a sensor state in place of the number.
    case sensorState(PumpCGMState)
    /// A Libre's Check BG icon.
    case checkBG
    /// The pump's calculator doesn't allow its reading to fill in a correction.
    case autoFillOff
    /// The pump's CGM state wasn't read for this dose, so it can't be checked.
    case cgmStateNotRead
}

public struct PumpBattery: Sendable, Hashable, Codable {
    public var percent: Int
    /// Whether the pump says it is charging. `nil` when it didn't say.
    public var isCharging: Bool?
    public init(percent: Int, isCharging: Bool?) {
        self.percent = percent
        self.isCharging = isCharging
    }
}

/// What basal delivery the pump reports.
public enum BasalDeliveryState: Sendable, Hashable, Codable {
    /// Delivering at this rate, from the profile or Control-IQ, or from a temp rate the pump's home screen
    /// hasn't shown.
    case active(unitsPerHour: Double)
    /// A temp rate set on the pump: the rate delivered now, and the temp rate's percent of the profile's
    /// rate, or `nil` until it is read.
    case tempRate(unitsPerHour: Double, percent: Int?)
    /// Insulin delivery is suspended.
    case suspended
    /// Basal-IQ has stopped basal for a predicted low. Unlike `suspended`, the pump still delivers a bolus.
    case basalIQSuspended

    public var isSuspended: Bool { self == .suspended }
}

/// The status icons the pump's home screen shows beside the CGM and the bolus. Display only: nothing here
/// is a dose input, and the icons' meanings in each pump state are unverified.
public struct PumpStatusIcons: Sendable, Hashable, Codable {
    /// The bolus icon, when it shows a bolus running.
    public var bolus: Bolus?
    /// The transmitter icon, when it shows one.
    public var transmitter: Transmitter?
    /// The blood-drop icon: the CGM wants a calibration.
    public var calibrationDue: Bool

    public enum Bolus: String, Sendable, Hashable, Codable {
        /// A bolus is running.
        case bolus
        /// A Control-IQ automatic bolus is running.
        case autoBolus
    }

    public enum Transmitter: String, Sendable, Hashable, Codable {
        case inRange, outOfRange
    }

    public init(bolus: Bolus? = nil, transmitter: Transmitter? = nil, calibrationDue: Bool = false) {
        self.bolus = bolus
        self.transmitter = transmitter
        self.calibrationDue = calibrationDue
    }
}

/// When the CGM sensor started and was last calibrated, as the pump reports them, placed in phone time.
/// `nil` for a time the pump reports as unset or that couldn't be placed.
public struct PumpCGMSessionTimes: Sendable, Hashable, Codable {
    public var sensorStarted: Date?
    public var lastCalibration: Date?

    public init(sensorStarted: Date?, lastCalibration: Date?) {
        self.sensorStarted = sensorStarted
        self.lastCalibration = lastCalibration
    }
}

/// The CGM session as the pump's CGM status B reports it (pumpX2's CgmStatusV2), which t:connect reads at
/// API 3.2 or later. Display, the bedtime check and whether a calibration is offered: no dose reads it.
public struct PumpCGMSession: Sendable, Hashable, Codable {
    /// The sensor type (byte 18, pumpX2's ids).
    public enum Sensor: Sendable, Hashable, Codable {
        case none, g6, libre2, g7
        case unknown(Int)
        public init(id: Int) {
            switch id {
            case 0: self = .none
            case 1: self = .g6
            case 2: self = .libre2
            case 3: self = .g7
            default: self = .unknown(id)
            }
        }
    }

    /// The transmitter's battery (byte 9, pumpX2's ids), which Tandem's apps show for a G6 only.
    public enum TransmitterBattery: String, Sendable, Hashable, Codable {
        case unavailable, error, expired, ok, outOfRange
        public init?(id: Int) {
            switch id {
            case 0: self = .unavailable
            case 1: self = .error
            case 2: self = .expired
            case 3: self = .ok
            case 4: self = .outOfRange
            default: return nil
            }
        }
    }

    /// The session's state (byte 0, pumpX2's ids).
    public enum State: Sendable, Hashable, Codable {
        case stopped, startPending, active, stopPending
        case unknown(Int)
        public init(id: Int) {
            switch id {
            case 0: self = .stopped
            case 1: self = .startPending
            case 2: self = .active
            case 3: self = .stopPending
            default: self = .unknown(id)
            }
        }

        /// Running as Tandem's Mobi app counts it on its CGM screens: a session active or starting. A stop pending
        /// counts as stopped there; a state faBolus doesn't know is neither, so nothing is offered from it.
        public var isRunning: Bool? {
            switch self {
            case .startPending, .active: return true
            case .stopped, .stopPending: return false
            case .unknown: return nil
            }
        }
    }

    public var sensor: Sensor
    /// The session's time left when read (bytes 14-17), seconds.
    public var secondsRemaining: Int
    /// The session's length (bytes 10-13), seconds.
    public var durationSeconds: Int
    /// A G7's 12-hour grace period is running (byte 19).
    public var gracePeriod: Bool
    public var transmitterBattery: TransmitterBattery?
    /// The session's state, or nil from a session saved before it was kept.
    public var state: State?
    /// The sensor's warm-up time left when read, seconds: CGM status C's bytes 22-23. Nil from status B, which
    /// doesn't carry it.
    public var warmUpSecondsRemaining: Int?

    public init(
        sensor: Sensor, secondsRemaining: Int, durationSeconds: Int, gracePeriod: Bool,
        transmitterBattery: TransmitterBattery?, state: State? = nil, warmUpSecondsRemaining: Int? = nil
    ) {
        self.sensor = sensor
        self.secondsRemaining = secondsRemaining
        self.durationSeconds = durationSeconds
        self.gracePeriod = gracePeriod
        self.transmitterBattery = transmitterBattery
        self.state = state
        self.warmUpSecondsRemaining = warmUpSecondsRemaining
    }

    /// A G7's grace period, which its time left includes until the grace period starts.
    public static let g7GracePeriod: TimeInterval = 12 * 3600

    /// The time left as t:connect shows it ("Sensor Time Remaining"): for a G7 or a Libre 2 only (it
    /// hides the row for a G6), and for a G7 outside its grace period less the grace period, so it ends
    /// when the sensor expires. `nil` where t:connect shows none.
    public var shownSecondsRemaining: TimeInterval? {
        switch sensor {
        case .g7: return max(0, TimeInterval(secondsRemaining) - (gracePeriod ? 0 : Self.g7GracePeriod))
        case .libre2: return max(0, TimeInterval(secondsRemaining))
        case .none, .g6, .unknown: return nil
        }
    }
}

/// The pump's own settings that faBolus reads (pumpX2's PumpSettings, op 83). Display and the bedtime
/// check only.
public struct PumpUserSettings: Sendable, Hashable, Codable {
    /// The low-insulin alert's level, units (byte 0).
    public var lowInsulinThresholdUnits: Int
    /// Auto-Off is on (byte 2): the pump alarms after this long with no button pressed.
    public var autoOffEnabled: Bool
    /// Auto-Off's time, hours (bytes 3-4).
    public var autoOffHours: Int

    public init(lowInsulinThresholdUnits: Int, autoOffEnabled: Bool, autoOffHours: Int) {
        self.lowInsulinThresholdUnits = lowInsulinThresholdUnits
        self.autoOffEnabled = autoOffEnabled
        self.autoOffHours = autoOffHours
    }
}

/// One of the pump's four Control-IQ Sleep schedules (pumpX2's ControlIQSleepSchedule, op 107).
public struct ControlIQSleepSchedule: Sendable, Hashable, Codable {
    public var enabled: Bool
    /// The days it runs: Monday is bit 0, Sunday bit 6 (pumpX2's MultiDay).
    public var days: Int
    /// Minutes after midnight.
    public var startMinutes: Int
    public var endMinutes: Int

    public init(enabled: Bool, days: Int, startMinutes: Int, endMinutes: Int) {
        self.enabled = enabled
        self.days = days
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
    }

    /// Whether it starts on the day `date` falls on in `calendar`.
    public func starts(on date: Date, calendar: Calendar) -> Bool {
        guard enabled else { return false }
        // Calendar weekdays run Sunday 1 to Saturday 7; the pump's bits run Monday 0 to Sunday 6.
        let bit = (calendar.component(.weekday, from: date) + 5) % 7
        return days & (1 << bit) != 0
    }
}

/// The bolus the pump says it is delivering.
public enum PumpBolusState: Sendable, Hashable, Codable {
    case noBolus
    case inProgress(DoseEntry)
}

/// The bolus calculator settings the pump resolves for its active profile and time segment. They
/// arrive together in one reply, so they share one timestamp and are never half-updated.
public struct BolusCalculatorSettings: Sendable, Hashable, Codable {
    /// Grams of carbohydrate per unit.
    public var carbRatio: Double
    /// Correction factor: mg/dL lowered per unit.
    public var correctionFactor: Int
    /// Target glucose, mg/dL.
    public var targetMgdl: Int
    /// The pump's configured max bolus, units.
    public var maxBolusUnits: Double
    /// The IOB the calculator reply itself reports, units, when it reported one. The dose subtracts the
    /// separate IOB reading; this one only checks it, because right after a bolus one of the two can lag.
    public var insulinOnBoardUnits: Double?
    /// Whether the pump lets its CGM reading fill in a correction, when it said. `false` turns off every
    /// automatic correction from the pump's reading.
    public var glucoseAutoFillAllowed: Bool?
    /// The insulin left in the cartridge, whole units, as the calculator reply reports it.
    public var insulinRemainingUnits: Double?
    /// The insulin bolused in the last hour, units, as the calculator reply reports it.
    public var bolusedLastHourUnits: Double?
    /// The pump's own word that too many boluses were asked for in a short time, when it said.
    public var tooManyBoluses: TooManyBoluses?
    /// Whether the active profile takes carbs (the reply's carb entry, byte 13), when it said. With carbs
    /// off, Tandem's apps take the calculator's food entry as insulin units, not grams, and send no carbs.
    public var carbEntryEnabled: Bool?

    /// Carbs are off on the pump: the calculator's food entry is units, and no carb amount goes.
    public var carbsOff: Bool { carbEntryEnabled == false }

    /// The calculator reply's two too-many-boluses flags. Either set means the pump may stop tracking that
    /// limit if the user goes on.
    public struct TooManyBoluses: Sendable, Hashable, Codable {
        /// The max hourly bolus limit (byte 24).
        public var hourlyLimit: Bool
        /// IOB (byte 25).
        public var insulinOnBoard: Bool
        public init(hourlyLimit: Bool, insulinOnBoard: Bool) {
            self.hourlyLimit = hourlyLimit
            self.insulinOnBoard = insulinOnBoard
        }
        public var isSet: Bool { hourlyLimit || insulinOnBoard }
    }

    /// The pump's own CGM reading the reply carries for its calculator (bytes 1-2), when the reply says it
    /// is valid and its time (byte 26) could be placed. `nil` otherwise, and then the pump's CGM corrects
    /// nothing.
    public var reading: Reading?

    /// A calculator reading: its value, when the pump took it, and whether it is the sensor's LOW or HIGH.
    public struct Reading: Sendable, Hashable, Codable {
        public var mgdl: Int
        public var measuredAt: Date
        public var outOfRange: GlucoseOutOfRange?

        public init(mgdl: Int, measuredAt: Date, outOfRange: GlucoseOutOfRange? = nil) {
            self.mgdl = mgdl
            self.measuredAt = measuredAt
            self.outOfRange = outOfRange
        }
    }

    public init(
        carbRatio: Double, correctionFactor: Int, targetMgdl: Int, maxBolusUnits: Double,
        insulinOnBoardUnits: Double? = nil, glucoseAutoFillAllowed: Bool? = nil, insulinRemainingUnits: Double? = nil,
        bolusedLastHourUnits: Double? = nil, tooManyBoluses: TooManyBoluses? = nil, carbEntryEnabled: Bool? = nil,
        reading: Reading? = nil
    ) {
        self.reading = reading
        self.carbRatio = carbRatio
        self.correctionFactor = correctionFactor
        self.targetMgdl = targetMgdl
        self.maxBolusUnits = maxBolusUnits
        self.insulinOnBoardUnits = insulinOnBoardUnits
        self.glucoseAutoFillAllowed = glucoseAutoFillAllowed
        self.insulinRemainingUnits = insulinRemainingUnits
        self.bolusedLastHourUnits = bolusedLastHourUnits
        self.tooManyBoluses = tooManyBoluses
        self.carbEntryEnabled = carbEntryEnabled
    }

    /// A carb ratio, correction factor or target of zero (or less) is impossible, so such a set isn't a
    /// reading the calculator can use. With carbs off the calculator never divides by the carb ratio, so
    /// it isn't needed then (what the pump reports for it with carbs off isn't known).
    public var isUsable: Bool {
        (carbsOff || (carbRatio.isFinite && carbRatio > 0)) && correctionFactor > 0 && targetMgdl > 0
    }
}

public struct ControlIQStatus: Sendable, Hashable, Codable {
    public var isEnabled: Bool
    public var activity: ControlIQActivity
    public init(isEnabled: Bool, activity: ControlIQActivity) {
        self.isEnabled = isEnabled
        self.activity = activity
    }
}

/// The pump's cartridge load state (pumpx2 `LoadStatus.loadStateId`).
public struct CartridgeLoadState: Sendable, Hashable, Codable {
    public var rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Change cartridge (0), load cartridge (1) and prime tubing (2): Tandem's own loading-state
    /// triad, during which a bolus is impossible. Prime cannula (3) and prime nudge (4) aren't included,
    /// because whether the pump refuses a bolus then hasn't been checked.
    public var isLoading: Bool { (0...2).contains(rawValue) }
}

/// Whether the cartridge allows a bolus attempt.
public enum CartridgeReadiness: Sendable, Hashable {
    /// The pump reported a state other than loading.
    case ready
    /// The pump reported a loading state. A bolus is blocked.
    case notReady
    /// Not read, or the pump doesn't answer the read. A bolus is allowed with a notice, and the pump
    /// refuses without a cartridge.
    case unknown
}

/// The cartridge gauge's own fill status (InsulinStatus byte 2), as Tandem's Mobi app reads it: its "low"
/// and "empty" come from here rather than from comparing the level with a threshold.
public enum CartridgeGauge: String, Sendable, Hashable, Codable {
    case normal
    /// More insulin than the gauge shows.
    case plus
    case low
    case empty
}

/// A temp rate as TempRateStatus reports it: its percent of the profile's rate and when it ends.
public struct PumpTempRate: Sendable, Hashable, Codable {
    public var percent: Int
    /// When it ends, placed in phone time from the pump's start time and duration; `nil` when it can't be
    /// placed.
    public var endsAt: Date?

    public init(percent: Int, endsAt: Date?) {
        self.percent = percent
        self.endsAt = endsAt
    }
}

/// The pump's alert snooze setting, as a Mobi reports it (its snooze settings, op 116 on a Mobi).
public struct PumpAlertSnooze: Sendable, Hashable, Codable {
    public var enabled: Bool
    /// The snooze's length, minutes (Tandem's Mobi app offers 10, 20 and 30).
    public var minutes: Int

    public init(enabled: Bool, minutes: Int) {
        self.enabled = enabled
        self.minutes = minutes
    }
}

/// The pump's negotiated API version. Says nothing about the model: a t:slim X2 reports 4.0.
public struct PumpAPIVersion: Sendable, Hashable, Codable, Comparable {
    public var major: Int
    public var minor: Int
    public init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }

    public static func < (a: PumpAPIVersion, b: PumpAPIVersion) -> Bool { (a.major, a.minor) < (b.major, b.minor) }

    static let v3_0 = PumpAPIVersion(major: 3, minor: 0)
    static let v3_1 = PumpAPIVersion(major: 3, minor: 1)
    static let v3_2 = PumpAPIVersion(major: 3, minor: 2)
    static let v4_1 = PumpAPIVersion(major: 4, minor: 1)
}

/// Everything the app knows about the pump, each value with its measurement time, receipt time and
/// source, or `nil` when it hasn't been read. There are no zero placeholders. `PumpSession` owns it and
/// reports changes as `PumpEvent`s.
///
/// Freshness is always decided from a value's measurement time. The `…IfFresh` accessors are for
/// display; dose decisions use the calculator-input gate, which applies the same windows.
public struct PumpState: Sendable, Hashable, Codable {
    public var link: PumpLinkState = .disconnected
    /// From the stored pairing, so a reconnect without an advertisement still knows it.
    public var model: PumpModel = .unknown
    public var apiVersion: Observed<PumpAPIVersion>?
    /// The models the build connects to and delivers to, which `capabilities` applies. The session sets it
    /// from its configuration: `.thisBuild` in the app; wider only in tests that drive a pump this build
    /// doesn't take.
    public var support: PumpSupport = .thisBuild

    public var glucose: Observed<PumpGlucose>?
    /// The pump's CGM state from its home screen, read with the glucose.
    public var cgmDisplay: Observed<PumpCGMDisplay>?
    /// Insulin on board, units.
    public var insulinOnBoard: Observed<Double>?
    /// Units left in the cartridge. `0` is a real reading: an empty cartridge.
    public var reservoirUnits: Observed<Double>?
    public var battery: Observed<PumpBattery>?
    public var basalDeliveryState: Observed<BasalDeliveryState>?
    public var bolusState: Observed<PumpBolusState>?
    public var lastBolus: Observed<DoseEntry>?
    public var bolusCalculator: Observed<BolusCalculatorSettings>?
    /// The pump's max basal rate limit, units per hour.
    public var maxBasalUnitsPerHour: Observed<Double>?
    public var controlIQ: Observed<ControlIQStatus>?
    public var cartridge: Observed<CartridgeLoadState>?
    /// A CGM sensor session is running on the pump. A warming-up session has no glucose yet.
    public var cgmSessionActive: Observed<Bool>?
    /// A sensor session counts as running for the Dexcom writes Tandem's Mobi app offers only without one: active
    /// or with its start pending (where it offers Stop), not stopped or stopping (where it offers Start). Set
    /// with `cgmSessionActive`; nil when the pump reported a state it doesn't list.
    public var cgmSessionRunning: Observed<Bool>?
    public var alerts: Observed<[PumpAlert]>?
    /// The CGM hardware string the pump reports (op-96). With a Dexcom G6 it is expected to be the
    /// transmitter ID, which is unverified; it is passed on as the pump's string, never as a confirmed ID.
    public var cgmHardwareInfo: Observed<String>?
    /// The pump's home-screen status icons. Display only.
    public var statusIcons: Observed<PumpStatusIcons>?
    /// The time left of insulin action, seconds, from the IOB reply, only when the pump's IOB model is
    /// Mudaliar (Control-IQ off), as t:connect shows it. Display only.
    public var insulinActionTimeLeft: Observed<TimeInterval>?
    /// When the CGM sensor started and was last calibrated. Display only.
    public var cgmSessionTimes: Observed<PumpCGMSessionTimes>?
    /// The cartridge level below which t:connect marks it low, units. Display only.
    public var insulinLowThresholdUnits: Observed<Double>?
    /// The pump's home screen shows a "+" before the cartridge's units. Display only.
    public var insulinPlus: Observed<Bool>?
    /// The CGM session from CGM status B: the sensor type, its time left and the transmitter's battery.
    public var cgmSession: Observed<PumpCGMSession>?
    /// The pump's low-insulin level and Auto-Off.
    public var pumpSettings: Observed<PumpUserSettings>?
    /// The pump's Control-IQ Sleep schedules, in its order.
    public var sleepSchedules: Observed<[ControlIQSleepSchedule]>?
    /// The active insulin delivery profile, read whole. Informational: never read by the dose path.
    public var profile: Observed<InsulinDeliveryProfile>?
    /// The feature bits read from the pump, as far as the app decides anything from them.
    public var features: Observed<PumpFeatures>?
    /// The cartridge gauge's fill status, on a pump whose read plan takes low and empty from it.
    public var cartridgeGauge: Observed<CartridgeGauge>?
    /// The running temp rate's percent and end, on a pump whose read plan reads TempRateStatus; `nil` inside
    /// when none runs.
    public var tempRate: Observed<PumpTempRate?>?
    /// The pump's own clock when read: its local seconds since 2008, as it keeps them (set by hand, no time
    /// zone). Display only.
    public var pumpTime: Observed<UInt32>?
    /// The pump's max bolus setting, units (GlobalMaxBolusSettings), on a pump whose read plan reads it.
    /// Display only: a dose takes the max bolus from the calculator's settings.
    public var maxBolusUnits: Observed<Double>?
    /// The pump's alert snooze setting, on a pump whose plan reads it. Display only.
    public var alertSnooze: Observed<PumpAlertSnooze>?
    /// Every personal profile on the pump, in its slot order (the active one first), read only while the profiles
    /// screens are open or a profile notice comes then, on a pump whose profiles are edited from the phone. Never
    /// read by the dose path.
    public var personalProfiles: Observed<[PersonalProfile]>?
    /// The pump's reminders, read while their screens are open and after each change to one. Display only.
    public var reminders: Observed<PumpReminders>?
    /// The pump's own CGM alerts (high and low, rise and fall, out of range), each read while its screen is open
    /// and after each change to it. Display only.
    public var cgmGlucoseAlerts: Observed<PumpCGMGlucoseAlerts>?
    public var cgmRateAlerts: Observed<PumpCGMRateAlerts>?
    public var cgmOutOfRangeAlert: Observed<PumpCGMOutOfRangeAlert>?
    /// The pump's sounds and its CGM alerts' sound, on a pump whose sounds are set from the phone, each read while
    /// the sounds screen is open and after each change. Display only.
    public var pumpSounds: Observed<PumpSounds>?
    public var cgmAlertSound: Observed<PumpCGMSound>?
    /// Control-IQ's settings (ControlIQInfo's weight and total daily insulin beside the switch), from a whole reply
    /// only. Never read by the dose path.
    public var controlIQSettings: Observed<ControlIQSettings>?
    /// The pump's quick bolus settings (PumpGlobals), from a whole reply only, read while the quick bolus screen
    /// opens and after a write from it. Never read by the dose path: the pump applies them to its own button.
    public var quickBolus: Observed<QuickBolusSettings>?

    /// - Parameter support: the models the build connects to and delivers to. One place gives it to the app
    ///   and the session alike (`PumpSession.support`), so an empty state never disagrees with the session's.
    public init(support: PumpSupport = .thisBuild) {
        self.support = support
    }

    /// The phone's clock was set by `seconds` (back when negative) since these readings were taken: their
    /// stamps move with it, so each reading's age stays the time that really passed since it, and one read
    /// before a dose's refresh still reads as before it.
    public mutating func phoneClockSet(by seconds: TimeInterval) {
        func move<T>(_ reading: inout Observed<T>?) {
            reading?.measuredAt.addTimeInterval(seconds)
            reading?.receivedAt.addTimeInterval(seconds)
        }
        move(&apiVersion)
        move(&glucose)
        move(&cgmDisplay)
        move(&insulinOnBoard)
        move(&reservoirUnits)
        move(&battery)
        move(&basalDeliveryState)
        move(&bolusState)
        move(&lastBolus)
        if let bolus = lastBolus?.value {
            // Its own times were placed by the pump-clock anchor in the clock before the step.
            lastBolus?.value = DoseEntry(
                startDate: bolus.startDate.addingTimeInterval(seconds),
                endDate: bolus.endDate.addingTimeInterval(seconds), programmedUnits: bolus.programmedUnits,
                deliveredUnits: bolus.deliveredUnits, syncIdentifier: bolus.syncIdentifier)
        }
        move(&bolusCalculator)
        // The calculator's reading time was placed by the anchor too, and a correction is aged from it.
        bolusCalculator?.value.reading?.measuredAt.addTimeInterval(seconds)
        move(&maxBasalUnitsPerHour)
        move(&controlIQ)
        move(&cartridge)
        move(&cgmSessionActive)
        move(&cgmSessionRunning)
        move(&alerts)
        move(&cgmHardwareInfo)
        move(&statusIcons)
        move(&insulinActionTimeLeft)
        move(&cgmSessionTimes)
        move(&insulinLowThresholdUnits)
        move(&insulinPlus)
        move(&cgmSession)
        move(&pumpSettings)
        move(&sleepSchedules)
        move(&profile)
        move(&features)
        move(&cartridgeGauge)
        move(&tempRate)
        move(&pumpTime)
        move(&maxBolusUnits)
        move(&alertSnooze)
        move(&personalProfiles)
        move(&reminders)
        move(&cgmGlucoseAlerts)
        move(&cgmRateAlerts)
        move(&cgmOutOfRangeAlert)
        move(&pumpSounds)
        move(&cgmAlertSound)
        move(&controlIQSettings)
        move(&quickBolus)
        // Placed by the pump-clock anchor in the clock before the step, like the last bolus's times.
        if let rate = tempRate?.value, let ends = rate.endsAt {
            tempRate?.value = PumpTempRate(percent: rate.percent, endsAt: ends.addingTimeInterval(seconds))
        }
        // The pump's clock didn't move, so the phone's lead over it changed by the step.
        profile?.value.wallClockOffset -= seconds
        // Like the last bolus's, these times were placed by the pump-clock anchor in the clock before the step.
        if let times = cgmSessionTimes?.value {
            cgmSessionTimes?.value = PumpCGMSessionTimes(
                sensorStarted: times.sensorStarted?.addingTimeInterval(seconds),
                lastCalibration: times.lastCalibration?.addingTimeInterval(seconds))
        }
    }

    /// Names one observed value, so an event can say which readings changed without the receiver
    /// comparing states.
    public enum Reading: String, Sendable, Hashable, Codable, CaseIterable {
        case apiVersion, glucose, insulinOnBoard, reservoirUnits, battery, basalDeliveryState, bolusState
        case lastBolus, bolusCalculator, maxBasalUnitsPerHour, controlIQ, cartridge, cgmSessionActive, alerts
        case cgmHardwareInfo, cgmDisplay, statusIcons, insulinActionTimeLeft, cgmSessionTimes
        case insulinLowThresholdUnits, insulinPlus, cgmSession, pumpSettings, sleepSchedules, profile
        case features, cartridgeGauge, tempRate, pumpTime, maxBolusUnits, alertSnooze, cgmSessionRunning
        case personalProfiles, reminders
        case cgmGlucoseAlerts, cgmRateAlerts, cgmOutOfRangeAlert, controlIQSettings, quickBolus
        case pumpSounds, cgmAlertSound
    }

    /// What the app does with this pump: its model (from the pairing) at the API version it reported, with
    /// the feature bits read from it (none assumed before they are).
    public var capabilities: PumpCapabilities {
        PumpCapabilities.derive(
            model: model, apiVersion: apiVersion?.value, features: features?.value ?? [], support: support)
    }

    // MARK: - Freshness
    //
    // Every check takes the windows as a value (`FreshnessThresholds`), so the dose path and the display
    // decide from the same windows the caller holds, never from a process-wide setting.

    /// There is a glucose reading and it is older than the glucose window, or its time can't be trusted:
    /// shown marked as stale, never as current. No reading at all is "no data", not stale; use
    /// `glucoseIfFresh` wherever a current value is needed.
    public func isGlucoseStale(thresholds: FreshnessThresholds, now: Date = Date()) -> Bool {
        glucose?.isStale(after: thresholds.glucoseStaleAfter, now: now) ?? false
    }

    /// The glucose reading while it is current, else `nil`.
    public func glucoseIfFresh(thresholds: FreshnessThresholds, now: Date = Date()) -> PumpGlucose? {
        glucose?.valueIfFresh(within: thresholds.glucoseStaleAfter, now: now)
    }

    /// Readings closer together than this are the same sensor reading: the CGM status and the calculator
    /// snapshot place one reading through anchors that may differ by a moment, and a CGM sends a new one only
    /// every 5 minutes.
    public static let sameReadingSlack: TimeInterval = 30

    /// The reading a correction is computed from. The pump's own is the one its calculator reply carries,
    /// aged from that reply's reading time, as t:connect's calculator takes it, not the latest CGM reading;
    /// with none there, the pump's CGM corrects nothing. A reading from another glucose source stays that
    /// source's.
    public var correctionReading: Observed<PumpGlucose>? {
        if let glucose, glucose.source != .pump { return glucose }
        guard let calculator = bolusCalculator, let reading = calculator.value.reading else { return nil }
        return Observed(
            PumpGlucose(mgdl: reading.mgdl, trend: glucose?.value.trend, outOfRange: reading.outOfRange),
            measuredAt: reading.measuredAt, receivedAt: calculator.receivedAt, source: calculator.source)
    }

    /// The correction reading when it may correct a dose by itself: fresh, and with no caution from the pump.
    /// The only form that may fill a correction.
    public func glucoseForCorrection(
        thresholds: FreshnessThresholds, now: Date = Date(), cgmStateReadSince: Date? = nil
    ) -> PumpGlucose? {
        guard glucoseCaution(cgmStateReadSince: cgmStateReadSince) == nil else { return nil }
        return correctionReading?.valueIfFresh(within: thresholds.glucoseStaleAfter, now: now)
    }

    /// The pump's own reason its reading shouldn't correct a dose by itself, or `nil`. A reading from
    /// another glucose source is that source's to judge. `cgmStateReadSince`: the CGM state must have been
    /// received since then (the start of a dose attempt), else it can't be checked.
    public func glucoseCaution(cgmStateReadSince: Date? = nil) -> PumpGlucoseCaution? {
        guard let reading = correctionReading ?? glucose, reading.source == .pump else { return nil }
        if let range = reading.value.outOfRange { return .outOfRange(range) }
        // A Mobi is checked as Tandem's Mobi app's calculator checks it: from the calculator snapshot, read
        // for this dose. Its reading is there only when the snapshot marks it valid (LOW and HIGH are caught
        // above), and the pump's auto-fill flag must say it may fill one.
        guard capabilities.readPlan.correctionCheck == .homeScreenMirror else {
            guard let calculator = bolusCalculator, calculator.receivedAt >= (cgmStateReadSince ?? .distantPast)
            else { return .cgmStateNotRead }
            return calculator.value.glucoseAutoFillAllowed == true ? nil : .autoFillOff
        }
        guard let display = cgmDisplay, display.receivedAt >= (cgmStateReadSince ?? .distantPast) else {
            return .cgmStateNotRead
        }
        if display.value.state != .noError { return .sensorState(display.value.state) }
        if display.value.checkBG { return .checkBG }
        // The flag comes with the calculator settings: a dose from settings not read for the attempt has
        // already asked the user to accept the last-known ones, this flag with them.
        if bolusCalculator?.value.glucoseAutoFillAllowed == false { return .autoFillOff }
        return nil
    }

    /// IOB older than the IOB window isn't used without a prompt.
    public func isInsulinOnBoardStale(thresholds: FreshnessThresholds, now: Date = Date()) -> Bool {
        insulinOnBoard?.isStale(after: thresholds.insulinOnBoardStaleAfter, now: now) ?? true
    }

    /// Calculator settings older than the therapy window aren't used without a prompt. Settings that
    /// aren't usable count as stale.
    public func isBolusCalculatorStale(thresholds: FreshnessThresholds, now: Date = Date()) -> Bool {
        guard let bolusCalculator, bolusCalculator.value.isUsable else { return true }
        return bolusCalculator.isStale(after: thresholds.therapyStaleAfter, now: now)
    }

    /// Reservoir units while the reading is no older than the glucose window, else `nil`, so a value that
    /// has gone quiet shows as unknown rather than as current.
    public func reservoirUnitsIfFresh(thresholds: FreshnessThresholds, now: Date = Date()) -> Double? {
        reservoirUnits?.valueIfFresh(within: thresholds.glucoseStaleAfter, now: now)
    }

    /// Battery while the reading is no older than the glucose window, else `nil`.
    public func batteryIfFresh(thresholds: FreshnessThresholds, now: Date = Date()) -> PumpBattery? {
        battery?.valueIfFresh(within: thresholds.glucoseStaleAfter, now: now)
    }

    /// IOB on the same window the dose path gates on, so the display and the calculator can't disagree
    /// about whether it is current.
    public func insulinOnBoardIfFresh(thresholds: FreshnessThresholds, now: Date = Date()) -> Double? {
        insulinOnBoard?.valueIfFresh(within: thresholds.insulinOnBoardStaleAfter, now: now)
    }

    /// Calculator settings on the same window the dose path gates on.
    public func bolusCalculatorIfFresh(thresholds: FreshnessThresholds, now: Date = Date()) -> BolusCalculatorSettings?
    {
        isBolusCalculatorStale(thresholds: thresholds, now: now) ? nil : bolusCalculator?.value
    }

    /// When the CGM session ends as t:connect shows its time left (`PumpCGMSession.shownSecondsRemaining`),
    /// counted from when it was read. `nil` where t:connect shows none.
    public var cgmSessionEnd: Date? {
        guard let session = cgmSession, let left = session.value.shownSecondsRemaining else { return nil }
        return session.agedFrom.addingTimeInterval(left)
    }

    // MARK: - Cartridge

    public var cartridgeReadiness: CartridgeReadiness {
        guard let cartridge else { return .unknown }
        return cartridge.value.isLoading ? .notReady : .ready
    }
}
