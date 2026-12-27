import Foundation
import Observation
import RemoteHost
import StatusContent
import faBolusCore

/// How a bolus is entered by default: through the calculator from carbs, or as units.
public enum BolusEntryMode: String, Codable, Sendable, CaseIterable {
    case carbs, units
}

/// The user's settings, one stored value each. The phone's screens, the watch's config, the widgets and
/// the Live Activity all read these same values, so no setting the phone and the watch share has a
/// second copy. Pairing, the alert switches and the CGM source keep their own stores (`PumpSession`,
/// `AlertCoordinator`, `GlucoseSourceRegistry`).
@Observable @MainActor
public final class AppSettings {
    @ObservationIgnored let defaults: UserDefaults

    // MARK: Bolus

    public var defaultBolusMode: BolusEntryMode { didSet { set(defaultBolusMode.rawValue, .defaultBolusMode) } }
    /// The units step of the bolus screen and the watch.
    public var bolusIncrement: Double { didSet { set(bolusIncrement, .bolusIncrement) } }
    /// The carbs step of the bolus screen and the watch.
    public var carbIncrement: Int { didSet { set(carbIncrement, .carbIncrement) } }
    /// Show the calculator's working on the bolus screen.
    public var showBolusReasoning: Bool { didSet { set(showBolusReasoning, .showBolusReasoning) } }
    /// The calculator's correction question is answered yes for the user: on the phone the corrected dose is
    /// chosen for them (both doses still show, and the other can still be tapped); the watch and the Live
    /// Activity don't ask, and dose with the correction. Off by default. It only answers that question: every
    /// other prompt and the final confirmation are asked as before.
    public var autoAcceptCorrection: Bool { didSet { set(autoAcceptCorrection, .autoAcceptCorrection) } }

    /// Tia mode: carb amounts are odd numbers of grams (or none) on the phone, the Live Activity and the watch,
    /// and a dose with an even amount is refused. Off by default.
    public var tiaMode: Bool { didSet { set(tiaMode, .tiaMode) } }
    /// Which way Tia mode makes an even amount odd, where a step or an entry lands on one. Down by default.
    public var tiaModeRounding: OddCarbs.Rounding { didSet { set(tiaModeRounding.rawValue, .tiaModeRounding) } }

    /// Tia mode's rule, `nil` while it's off.
    public var oddCarbs: OddCarbs? { tiaMode ? OddCarbs(rounding: tiaModeRounding) : nil }

    public static let bolusIncrements: [Double] = [0.05, 0.1, 0.5, 1, 2]
    public static let carbIncrements: [Int] = [1, 5, 10, 15]

    // MARK: Glucose display and chart

    public var glucoseUnit: GlucoseUnit { didSet { set(glucoseUnit.rawValue, .glucoseUnit) } }
    public var showGlucoseUnitLabels: Bool { didSet { set(showGlucoseUnitLabels, .showGlucoseUnitLabels) } }
    public var showGlucoseAxis: Bool { didSet { set(showGlucoseAxis, .showGlucoseAxis) } }
    public var showIOBAxis: Bool { didSet { set(showIOBAxis, .showIOBAxis) } }
    public var showBolusBars: Bool { didSet { set(showBolusBars, .showBolusBars) } }
    /// The basal line and suspended spans on the chart.
    public var showBasal: Bool { didSet { set(showBasal, .showBasal) } }
    /// The glucose chart's bounds, on the phone and (unless the watch override is set) the watch.
    public var glucosePlotFloor: Int { didSet { set(glucosePlotFloor, .glucosePlotFloor) } }
    public var glucosePlotCeiling: Int { didSet { set(glucosePlotCeiling, .glucosePlotCeiling) } }
    /// The watch's own chart bounds, ahead of the shared ones; `nil` follows the phone's.
    public var watchPlotFloor: Int? { didSet { set(watchPlotFloor, .watchPlotFloor) } }
    public var watchPlotCeiling: Int? { didSet { set(watchPlotCeiling, .watchPlotCeiling) } }
    /// Dots or a line, on every plot: the chart, the widgets, the Live Activity and the watch.
    public var glucosePlotStyle: GlucosePlotStyle { didSet { set(glucosePlotStyle.rawValue, .glucosePlotStyle) } }
    public var showStats: Bool { didSet { set(showStats, .showStats) } }
    /// Home's Details card is unfolded. It starts folded on a new install, whose tiles say the most needed already, and
    /// open on one from before it could fold.
    public var detailsOpen: Bool { didSet { set(detailsOpen, .detailsOpen) } }
    /// The chart draws the pump's own high and low CGM alert levels as lines, on a pump whose CGM alerts are set
    /// from the phone. Off by default.
    public var showPumpCGMAlertLimits: Bool { didSet { set(showPumpCGMAlertLimits, .showPumpCGMAlertLimits) } }
    /// The missed-meal alert's Bolus fills the bolus screen with its carb estimate (as units with carb entry
    /// off). Off by default: Bolus then opens an empty screen.
    public var missedMealPrefill: Bool { didSet { set(missedMealPrefill, .missedMealPrefill) } }
    /// The phone's Details rows, in order (`DetailsField`). Rows not listed are hidden.
    public var detailsOrder: [String] { didSet { set(detailsOrder, .detailsOrder) } }
    /// The dashboard's status pills, in order (`StatusPill`).
    public var pillsOrder: [String] { didSet { set(pillsOrder, .pillsOrder) } }

    // MARK: Freshness

    /// Glucose older than this many minutes is shown marked as stale.
    public var glucoseStaleMinutes: Int { didSet { set(glucoseStaleMinutes, .glucoseStaleMinutes) } }
    /// Minutes after going stale that a reading is hidden; `nil` never hides.
    public var glucoseHideDelayMinutes: Int? { didSet { set(glucoseHideDelayMinutes, .glucoseHideDelayMinutes) } }
    /// Reservoir, battery, basal and Control-IQ older than this many minutes are shown marked as stale.
    public var pumpStatusStaleMinutes: Int { didSet { set(pumpStatusStaleMinutes, .pumpStatusStaleMinutes) } }

    public static let glucoseStaleOptions = [4, 5, 6, 8, 10, 15, 20]
    public static let glucoseHideDelayOptions: [Int?] = [0, 5, 10, 15, 30, 45, nil]
    public static let pumpStatusStaleOptions = [5, 10, 15, 20, 30, 60]

    /// The one set of windows the phone, the watch, the widgets and the Live Activity use. IOB and the
    /// calculator settings keep their fixed windows: they guard doses.
    public var freshness: FreshnessThresholds {
        let stale = TimeInterval(glucoseStaleMinutes * 60)
        return FreshnessThresholds(
            glucoseStaleAfter: stale, glucoseHideAfter: glucoseHideDelayMinutes.map { stale + TimeInterval($0 * 60) },
            pumpStatusStaleAfter: TimeInterval(pumpStatusStaleMinutes * 60))
    }

    // MARK: Access

    /// Nothing on the phone may change the pump except cancelling and clearing alerts.
    public var phoneReadOnly: Bool { didSet { set(phoneReadOnly, .phoneReadOnly) } }
    /// No remote may change the pump except cancelling and clearing alerts.
    public var remotesReadOnly: Bool { didSet { set(remotesReadOnly, .remotesReadOnly) } }
    /// The watch may send boluses. Off by default.
    public var garminBolusEnabled: Bool { didSet { set(garminBolusEnabled, .garminBolusEnabled) } }
    /// The Macs that may send boluses, by their places (`RemotePeer.mac`). None by default, as the watch's switch is off;
    /// the remote size limit and the remotes' read-only switch apply to each.
    public var macsMayBolus: Set<Int> {
        didSet {
            set(macsMayBolus.sorted(), .macsMayBolus)
            // From when there was one Mac. Gone, so an earlier version never finds bolusing allowed that isn't.
            set(nil, .macBolusEnabled)
        }
    }
    /// The Apple Watch may send boluses. Off by default, as the Garmin's is, and under the same limit and switch.
    public var appleWatchBolusEnabled: Bool { didSet { set(appleWatchBolusEnabled, .appleWatchBolusEnabled) } }
    /// The Apple Watch asks for its passcode before a bolus, unless it has stayed on the wrist since it was unlocked. Off by
    /// default: the turn of the Crown is enough.
    public var appleWatchChecksWearer: Bool { didSet { set(appleWatchChecksWearer, .appleWatchChecksWearer) } }
    /// The watch doesn't say when the phone can't hear it (its messages stopped reaching the phone while the
    /// phone's still arrive), and doesn't hold its bolus button for it. Off by default: the notice shows.
    public var muteWatchOneWayNotice: Bool { didSet { set(muteWatchOneWayNotice, .muteWatchOneWayNotice) } }
    /// The largest bolus a remote may request; `nil` is no limit beyond the pump's.
    public var remoteBolusLimitUnits: Double? { didSet { set(remoteBolusLimitUnits, .remoteBolusLimitUnits) } }

    public static let remoteBolusLimitOptions: [Double] = [1, 2, 3, 5, 8, 10, 15, 20]

    // MARK: Watch

    public var watchDefaultBolusMode: BolusEntryMode {
        didSet { set(watchDefaultBolusMode.rawValue, .watchDefaultBolusMode) }
    }
    public var watchScreenOrder: [String] { didSet { set(watchScreenOrder, .watchScreenOrder) } }
    public var watchDefaultScreen: String { didSet { set(watchDefaultScreen, .watchDefaultScreen) } }
    public var watchDetailsOrder: [String] { didSet { set(watchDetailsOrder, .watchDetailsOrder) } }
    /// The watch goes to its clock screen once a bolus is sent, rather than to the one with the bolus button.
    public var watchClockAfterBolus: Bool { didSet { set(watchClockAfterBolus, .watchClockAfterBolus) } }
    /// What the watch's clock screen shows around the time and glucose.
    public var watchClock: WatchClockPreferences {
        didSet { set(try? JSONEncoder().encode(watchClock), .watchClock) }
    }
    public var watchChartRanges: [Int] { didSet { set(watchChartRanges, .watchChartRanges) } }
    public var complicationSlots: [String] { didSet { set(complicationSlots, .complicationSlots) } }
    /// The complication slots name what they show ("IOB 1.25"). Off by default: the value alone.
    public var complicationNames: Bool { didSet { set(complicationNames, .complicationNames) } }

    // MARK: Apple Watch

    public var appleWatchLayout: AppleWatchLayout {
        didSet { set(try? JSONEncoder().encode(appleWatchLayout), .appleWatchLayout) }
    }
    public var appleWatchDexcom: AppleWatchDexcom {
        didSet { set(try? JSONEncoder().encode(appleWatchDexcom), .appleWatchDexcom) }
    }

    // MARK: Live Activity

    public var liveActivityEnabled: Bool { didSet { set(liveActivityEnabled, .liveActivityEnabled) } }
    /// The Live Activity may bolus. Off by default, as the watch's is; the remote size limit and both
    /// read-only switches apply to it.
    public var liveActivityBolusEnabled: Bool {
        didSet { set(liveActivityBolusEnabled, .liveActivityBolusEnabled) }
    }
    public var liveActivityLayout: LiveActivityLayout {
        didSet { set(try? JSONEncoder().encode(liveActivityLayout), .liveActivityLayout) }
    }

    // MARK: Bedtime check

    /// What starts the bedtime check, the wake time, and what it looks at. Off until a trigger is on.
    public var bedtimeCheck: BedtimeCheckSettings {
        didSet { set(try? JSONEncoder().encode(bedtimeCheck), .bedtimeCheck) }
    }

    // MARK: Quiet mode

    /// faBolus's quiet mode, turned on by hand: what isn't let alert while quiet comes silently. Off by default.
    /// Read whether it is on through `AppModel.isQuiet`, which knows when it ends.
    public var quietNow: Bool { didSet { set(quietNow, .quietNow) } }
    /// When quiet mode turned on by hand ends by itself: a moment, so a relaunch or another time zone doesn't move
    /// it. `nil` lasts until it is turned off.
    public var quietUntil: Date? { didSet { set(quietUntil, .quietUntil) } }
    /// Quiet mode follows a Focus whose faBolus filter has "Quiet faBolus alerts" on. On by default; nothing
    /// is quiet until such a filter is added.
    public var quietFollowsFocus: Bool { didSet { set(quietFollowsFocus, .quietFollowsFocus) } }

    // MARK: Control-IQ automation

    /// Exercise and Sleep follow a Focus whose faBolus filter asks for one, and faBolus's Shortcuts actions may
    /// start and stop them, on a pump whose activities are switched from the phone. Off by default: neither a Focus
    /// nor a Shortcut changes anything on the pump until the user turns this on. The key predates Shortcuts.
    public var controlIQFollowsFocus: Bool { didSet { set(controlIQFollowsFocus, .controlIQFollowsFocus) } }

    // MARK: Pump sounds automation

    /// The pump's sounds follow a Focus whose faBolus filter sets them, and faBolus's Shortcuts action may set them,
    /// on a pump whose sounds are set from the phone. Off by default, as for Exercise and Sleep, and apart from
    /// that switch: a user may want one and not the other.
    public var pumpSoundsFollowFocus: Bool { didSet { set(pumpSoundsFollowFocus, .pumpSoundsFollowFocus) } }

    // MARK: The pump's log

    /// Every record of the pump's log is kept on this phone as the pump wrote it (`PumpLogFile`), until the history is
    /// deleted. Off by default: the phone otherwise keeps days.
    public var keepsPumpLog: Bool { didSet { set(keepsPumpLog, .keepsPumpLog) } }
    /// A record couldn't be added to it since it was last read whole.
    public var pumpLogHasGap: Bool { didSet { set(pumpLogHasGap, .pumpLogHasGap) } }

    // MARK: First run

    public var hasCompletedOnboarding: Bool { didSet { set(hasCompletedOnboarding, .hasCompletedOnboarding) } }
    public var notificationDisclosureShown: Bool {
        didSet { set(notificationDisclosureShown, .notificationDisclosureShown) }
    }
    /// The note about a pump with no screen was shown: its alerts can only be read and cleared on this phone. Apart from
    /// `notificationDisclosureShown`, whose note may have been read before any pump was paired.
    public var screenlessNoteShown: Bool { didSet { set(screenlessNoteShown, .screenlessNoteShown) } }

    /// The setup steps came up after the first pairing and were closed.
    public var setupStepsShown: Bool { didSet { set(setupStepsShown, .setupStepsShown) } }

    /// At launch, once: someone whose pump was paired before the note and the steps existed isn't shown them, and anyone
    /// else sees them when they pair.
    func settleFirstPairing(paired: PumpModel?) {
        if defaults.object(forKey: Key.screenlessNoteShown.rawValue) == nil {
            screenlessNoteShown = paired?.capabilities.controls == .phoneIsDisplay
        }
        if defaults.object(forKey: Key.setupStepsShown.rawValue) == nil { setupStepsShown = paired != nil }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let d = defaults
        func value<T>(_ key: Key) -> T? { d.object(forKey: key.rawValue) as? T }

        defaultBolusMode = (value(.defaultBolusMode)).flatMap(BolusEntryMode.init(rawValue:)) ?? .carbs
        bolusIncrement = value(.bolusIncrement).flatMap { Self.bolusIncrements.contains($0) ? $0 : nil } ?? 0.05
        carbIncrement = value(.carbIncrement).flatMap { Self.carbIncrements.contains($0) ? $0 : nil } ?? 5
        showBolusReasoning = value(.showBolusReasoning) ?? true
        autoAcceptCorrection = value(.autoAcceptCorrection) ?? false
        tiaMode = value(.tiaMode) ?? false
        tiaModeRounding = value(.tiaModeRounding).flatMap(OddCarbs.Rounding.init(rawValue:)) ?? .down

        glucoseUnit = value(.glucoseUnit).flatMap(GlucoseUnit.init(rawValue:)) ?? .mgdl
        showGlucoseUnitLabels = value(.showGlucoseUnitLabels) ?? false
        showGlucoseAxis = value(.showGlucoseAxis) ?? true
        showIOBAxis = value(.showIOBAxis) ?? true
        showBolusBars = value(.showBolusBars) ?? true
        showBasal = value(.showBasal) ?? true
        let plot = GlucosePlotScale.resolve(
            storedFloor: value(.glucosePlotFloor), storedCeiling: value(.glucosePlotCeiling))
        glucosePlotFloor = plot.floor
        glucosePlotCeiling = plot.ceiling
        if let floor: Int = value(.watchPlotFloor), let ceiling: Int = value(.watchPlotCeiling) {
            let watch = GlucosePlotScale.resolve(storedFloor: floor, storedCeiling: ceiling)
            watchPlotFloor = watch.floor
            watchPlotCeiling = watch.ceiling
        } else {
            watchPlotFloor = nil
            watchPlotCeiling = nil
        }
        glucosePlotStyle = value(.glucosePlotStyle).flatMap(GlucosePlotStyle.init(rawValue:)) ?? .default
        showStats = value(.showStats) ?? false
        let open: Bool = value(.detailsOpen) ?? value(.hasCompletedOnboarding) ?? false
        detailsOpen = open
        // Kept at once: by the next launch a new install has been set up, and would read as an old one.
        if d.object(forKey: Key.detailsOpen.rawValue) == nil { d.set(open, forKey: Key.detailsOpen.rawValue) }
        showPumpCGMAlertLimits = value(.showPumpCGMAlertLimits) ?? false
        missedMealPrefill = value(.missedMealPrefill) ?? false
        detailsOrder = Self.restoreOrder(
            value(.detailsOrder), allowed: DetailsField.allIDs, fallback: DetailsField.defaultIDs, mayBeEmpty: true)
        pillsOrder = Self.restoreOrder(value(.pillsOrder), allowed: StatusPill.allIDs, fallback: StatusPill.defaultIDs)

        glucoseStaleMinutes =
            value(.glucoseStaleMinutes).flatMap { Self.glucoseStaleOptions.contains($0) ? $0 : nil } ?? 6
        glucoseHideDelayMinutes = value(.glucoseHideDelayMinutes).flatMap {
            Self.glucoseHideDelayOptions.contains($0) ? $0 : nil
        }
        pumpStatusStaleMinutes =
            value(.pumpStatusStaleMinutes).flatMap { Self.pumpStatusStaleOptions.contains($0) ? $0 : nil } ?? 15

        phoneReadOnly = value(.phoneReadOnly) ?? false
        remotesReadOnly = value(.remotesReadOnly) ?? false
        garminBolusEnabled = value(.garminBolusEnabled) ?? false
        macsMayBolus = Set(value(.macsMayBolus) ?? (value(.macBolusEnabled) == true ? [0] : []))
        appleWatchBolusEnabled = value(.appleWatchBolusEnabled) ?? false
        appleWatchChecksWearer = value(.appleWatchChecksWearer) ?? false
        muteWatchOneWayNotice = value(.muteWatchOneWayNotice) ?? false
        remoteBolusLimitUnits = value(.remoteBolusLimitUnits).flatMap { (v: Double) in v.isFinite && v > 0 ? v : nil }

        watchDefaultBolusMode = value(.watchDefaultBolusMode).flatMap(BolusEntryMode.init(rawValue:)) ?? .carbs
        let watch = WatchPreferences()
        let screens = Self.restoreOrder(
            value(.watchScreenOrder), allowed: WatchScreen.allIDs, fallback: watch.screenOrder)
        watchScreenOrder = screens
        let screen: String? = value(.watchDefaultScreen)
        watchDefaultScreen = screen.flatMap { screens.contains($0) ? $0 : nil } ?? screens[0]
        watchDetailsOrder = Self.restoreOrder(
            value(.watchDetailsOrder), allowed: DetailsField.watchIDs, fallback: watch.detailsOrder, mayBeEmpty: true)
        watchClockAfterBolus = value(.watchClockAfterBolus) ?? false
        watchClock =
            (value(.watchClock) as Data?).flatMap { try? JSONDecoder().decode(WatchClockPreferences.self, from: $0) }
            ?? watch.clock
        let ranges = (value(.watchChartRanges) as [Int]?)?.filter { Self.watchChartRangeOptions.contains($0) }
        watchChartRanges = (ranges?.isEmpty ?? true) ? watch.watchChartRanges : Array(Set(ranges!)).sorted()
        complicationSlots = Array(
            Self.restoreOrder(
                value(.complicationSlots), allowed: Self.complicationFields, fallback: watch.complicationSlots
            ).prefix(3))
        complicationNames = value(.complicationNames) ?? false

        appleWatchLayout =
            ((value(.appleWatchLayout) as Data?).flatMap { try? JSONDecoder().decode(AppleWatchLayout.self, from: $0) }
            ?? AppleWatchLayout()).cleaned
        appleWatchDexcom =
            (value(.appleWatchDexcom) as Data?).flatMap { try? JSONDecoder().decode(AppleWatchDexcom.self, from: $0) }
            ?? AppleWatchDexcom()

        liveActivityEnabled = value(.liveActivityEnabled) ?? false
        liveActivityBolusEnabled = value(.liveActivityBolusEnabled) ?? false
        var layout =
            (value(.liveActivityLayout) as Data?).flatMap {
                try? JSONDecoder().decode(LiveActivityLayout.self, from: $0)
            }
            ?? LiveActivityLayout()
        // A span from before the current options becomes the nearest of them.
        layout.plotRangeHours = LiveActivityLayout.plotRange(layout.plotRangeHours)
        // The fields list could be saved with a field more than once; each shows once.
        layout.fields = layout.fields.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        liveActivityLayout = layout

        bedtimeCheck =
            (value(.bedtimeCheck) as Data?).flatMap { try? JSONDecoder().decode(BedtimeCheckSettings.self, from: $0) }
            ?? BedtimeCheckSettings()

        quietNow = value(.quietNow) ?? false
        quietUntil = value(.quietUntil)
        quietFollowsFocus = value(.quietFollowsFocus) ?? true
        controlIQFollowsFocus = value(.controlIQFollowsFocus) ?? false
        pumpSoundsFollowFocus = value(.pumpSoundsFollowFocus) ?? false
        keepsPumpLog = value(.keepsPumpLog) ?? false
        pumpLogHasGap = value(.pumpLogHasGap) ?? false

        hasCompletedOnboarding = value(.hasCompletedOnboarding) ?? false
        notificationDisclosureShown = value(.notificationDisclosureShown) ?? false
        screenlessNoteShown = value(.screenlessNoteShown) ?? false
        setupStepsShown = value(.setupStepsShown) ?? false
    }

    public nonisolated static let watchChartRangeOptions = [3, 6, 12, 24]
    public static let complicationFields = ["iob", "reservoir", "battery", "basal"]

    /// Stored ids that are known and unique, in stored order; the fallback when none is. `mayBeEmpty`: a list the user
    /// emptied stays empty.
    nonisolated static func restoreOrder(
        _ stored: [String]?, allowed: [String], fallback: [String], mayBeEmpty: Bool = false
    ) -> [String] {
        guard let stored else { return fallback }
        if mayBeEmpty, stored.isEmpty { return [] }
        var out: [String] = []
        for id in stored where allowed.contains(id) && !out.contains(id) { out.append(id) }
        return out.isEmpty ? fallback : out
    }

    // MARK: Storage

    /// Every key this app stores. `settingsSurviveARelaunch` checks the values come back through them.
    public enum Key: String, CaseIterable, Sendable {
        case defaultBolusMode, bolusIncrement, carbIncrement, showBolusReasoning, autoAcceptCorrection
        case glucoseUnit = "glucoseDisplayUnit"
        case showGlucoseUnitLabels, showGlucoseAxis, showIOBAxis, showBolusBars, showBasal, glucosePlotFloor
        case glucosePlotCeiling
        case watchPlotFloor = "glucosePlotFloorSmall"
        case watchPlotCeiling = "glucosePlotCeilingSmall"
        case glucosePlotStyle
        case showStats, detailsOrder, detailsOpen, pillsOrder
        case glucoseStaleMinutes, glucoseHideDelayMinutes, pumpStatusStaleMinutes
        case phoneReadOnly, remotesReadOnly, garminBolusEnabled, macBolusEnabled, macsMayBolus, muteWatchOneWayNotice
        case remoteBolusLimitUnits = "remoteBolusCeiling"
        case watchDefaultBolusMode
        case watchScreenOrder = "garminScreenOrder"
        case watchDefaultScreen = "garminDefaultScreen"
        case watchDetailsOrder, watchClock, watchClockAfterBolus, watchChartRanges
        case complicationSlots = "garminComplicationSlots"
        case complicationNames = "garminComplicationNames"
        case appleWatchBolusEnabled, appleWatchChecksWearer, appleWatchLayout, appleWatchDexcom
        case liveActivityEnabled, liveActivityLayout, liveActivityBolusEnabled
        case bedtimeCheck, quietNow, quietUntil, quietFollowsFocus, controlIQFollowsFocus, pumpSoundsFollowFocus
        case keepsPumpLog, pumpLogHasGap
        case hasCompletedOnboarding, notificationDisclosureShown, screenlessNoteShown, setupStepsShown
        case missedMealPrefill
        case tiaMode, tiaModeRounding
        case showPumpCGMAlertLimits
    }

    private func set(_ value: Any?, _ key: Key) {
        if let value { defaults.set(value, forKey: key.rawValue) } else { defaults.removeObject(forKey: key.rawValue) }
    }
}

/// A row of the Details card or of the watch's Details screen. Each shows exactly the rows chosen for it.
public enum DetailsField: String, CaseIterable, Sendable {
    case iob, reservoir, battery, cgm, lastBolus, carbRatio, isf, target, maxBolus
    /// When Control-IQ last auto-corrected. Off by default, and hidden while none is known.
    case autoCorrection
    /// When the CGM sensor started and was last calibrated, while a session runs and the pump reports them.
    case sensorStarted, lastCalibration
    /// The CGM session's time left and a G6 transmitter's battery, from CGM status B.
    case sensorTimeRemaining, transmitterBattery
    /// The pump's low-insulin alert level, its Auto-Off and tonight's Control-IQ Sleep schedule.
    case lowInsulinAlert, autoOff, sleepSchedule
    /// The basal going in; the watch's row, named for it on the wire, adds its share of the pump's maximum.
    case basal = "maxBasal"
    case controlIQ, pumpTime
    /// The watch's count of open alerts and its app's version, which the phone shows elsewhere.
    case alerts, version

    /// The rows the phone's card can show.
    public static var allIDs: [String] {
        allCases.filter { ![.alerts, .version].contains($0) }.map(\.rawValue)
    }
    /// Without the values the default pills already show.
    public static let defaultIDs = [
        "sensorStarted", "lastCalibration", "lastBolus", "carbRatio", "isf", "target", "maxBolus"
    ]
    /// The rows the watch can draw: the ones its contract names. The rest are the phone's.
    public static var watchIDs: [String] {
        let phoneOnly: [DetailsField] = [
            .sensorTimeRemaining, .transmitterBattery, .lowInsulinAlert, .autoOff, .sleepSchedule, .controlIQ, .pumpTime
        ]
        return allCases.filter { !phoneOnly.contains($0) }.map(\.rawValue)
    }

    public var label: String {
        switch self {
        case .iob: return "Active insulin"
        case .reservoir: return "Reservoir"
        case .battery: return "Pump battery"
        case .cgm: return "CGM"
        case .lastBolus: return "Last bolus"
        case .carbRatio: return "Carb ratio"
        case .isf: return "Correction factor"
        case .target: return "Target glucose"
        case .maxBolus: return "Max bolus"
        case .autoCorrection: return "Last auto-correction"
        case .sensorStarted: return "Sensor started"
        case .lastCalibration: return "Last calibration"
        case .sensorTimeRemaining: return "Sensor time left"
        case .transmitterBattery: return "Transmitter battery"
        case .lowInsulinAlert: return "Low insulin alert"
        case .autoOff: return "Auto-Off"
        case .sleepSchedule: return "Sleep schedule"
        case .basal: return "Basal rate"
        case .controlIQ: return "Control-IQ"
        case .pumpTime: return "Pump time"
        case .alerts: return "Alerts"
        case .version: return "App version"
        }
    }
}

/// A status pill on the dashboard.
public enum StatusPill: String, CaseIterable, Sendable {
    case iob, reservoir, battery, cgm, basal, controlIQ, lastBolus, carbRatio, isf, target, maxBolus
    /// The CGM session's time left, where it applies.
    case sensor

    public static var allIDs: [String] { allCases.map(\.rawValue) }
    public static let defaultIDs = ["iob", "reservoir", "battery", "cgm", "basal", "controlIQ"]

    public var label: String {
        switch self {
        case .iob: return "Active insulin"
        case .reservoir: return "Reservoir"
        case .battery: return "Pump battery"
        case .cgm: return "CGM"
        case .basal: return "Basal rate"
        case .controlIQ: return "Control-IQ"
        case .lastBolus: return "Last bolus"
        case .carbRatio: return "Carb ratio"
        case .isf: return "Correction factor"
        case .target: return "Target glucose"
        case .maxBolus: return "Max bolus"
        case .sensor: return "Sensor time left"
        }
    }
}

/// A screen of the watch app.
public enum WatchScreen: String, CaseIterable, Sendable {
    case glance, glucose, clock
    case bolusOnly = "bolusonly"
    case alerts, history, details

    public static var allIDs: [String] { allCases.map(\.rawValue) }

    public var label: String {
        switch self {
        case .glance: return "Glance (glucose + bolus)"
        case .glucose: return "Glucose only (no bolus button)"
        case .clock: return "Clock + glucose (no bolus)"
        case .bolusOnly: return "Bolus button only"
        case .alerts: return "Alerts"
        case .history: return "History plot"
        case .details: return "Details"
        }
    }
}
