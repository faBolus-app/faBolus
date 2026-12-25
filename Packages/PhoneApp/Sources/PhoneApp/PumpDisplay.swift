import Foundation
import faBolusCore

/// What the phone's screens show for each pump value at one moment: its text, whether it's known, and
/// whether it's stale. Every screen reads these, so the dashboard ring, the pills and the Details card can't
/// disagree about a value or its age. A value past its window shows as unknown ("—"), never as current; the
/// window is the one the phone uses for that value (glucose, IOB, therapy settings or pump status).
public struct PumpDisplay: Sendable {
    public static let unknown = "—"

    public struct Value: Sendable, Equatable {
        public var text: String
        public var isKnown: Bool
        /// Read once, but older than its window.
        public var isStale: Bool
        public static let unknown = Value(text: PumpDisplay.unknown, isKnown: false, isStale: false)
    }

    public enum Glucose: Sendable, Equatable {
        /// No reading at all.
        case none
        case current(mgdl: Int, trend: GlucoseTrend?, measuredAt: Date)
        /// Shown marked, with its age.
        case stale(mgdl: Int, trend: GlucoseTrend?, measuredAt: Date)
        /// Past the hide window: shown as "—".
        case hidden(measuredAt: Date)
    }

    public let pump: PumpState
    public let freshness: FreshnessThresholds
    public let unit: GlucoseUnit
    public let showUnitLabels: Bool
    public let lastAutoCorrection: Date?
    /// The newest bolus of the pump's history the phone holds.
    public let historyBolus: RecordedBolus?
    public let now: Date

    public init(
        pump: PumpState, freshness: FreshnessThresholds, unit: GlucoseUnit, showUnitLabels: Bool,
        lastAutoCorrection: Date?, historyBolus: RecordedBolus? = nil, now: Date
    ) {
        self.pump = pump
        self.freshness = freshness
        self.unit = unit
        self.showUnitLabels = showUnitLabels
        self.lastAutoCorrection = lastAutoCorrection
        self.historyBolus = historyBolus
        self.now = now
    }

    // MARK: Glucose

    public var glucose: Glucose {
        guard let g = pump.glucose else { return .none }
        guard g.isStale(after: freshness.glucoseStaleAfter, now: now) else {
            return .current(mgdl: g.value.mgdl, trend: g.value.trend, measuredAt: g.measuredAt)
        }
        if let hide = freshness.glucoseHideAfter, let age = g.age(now: now),
            age >= max(hide, freshness.glucoseStaleAfter)
        {
            return .hidden(measuredAt: g.measuredAt)
        }
        return .stale(mgdl: g.value.mgdl, trend: g.value.trend, measuredAt: g.measuredAt)
    }

    public var unitLabel: String { "mg/dL" }

    /// "3 min ago", "just now".
    public func age(_ date: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        return hours < 24 ? "\(hours) h ago" : "\(hours / 24) d ago"
    }

    // MARK: Pump values

    private func value<V>(_ o: Observed<V>?, window: TimeInterval, _ format: (V) -> String) -> Value {
        guard let o else { return .unknown }
        guard let v = o.valueIfFresh(within: window, now: now) else {
            return Value(text: Self.unknown, isKnown: false, isStale: true)
        }
        return Value(text: format(v), isKnown: true, isStale: false)
    }

    public var insulinOnBoard: Value {
        value(pump.insulinOnBoard, window: freshness.insulinOnBoardStaleAfter) { formatUnits($0) }
    }

    private var readPlan: PumpReadPlan { pump.capabilities.readPlan }

    /// The cartridge as every surface shows it (`CartridgeShown`), on the pump-status window.
    public var cartridge: CartridgeShown { pump.cartridgeShown(within: freshness.pumpStatusStaleAfter, now: now) }

    /// The cartridge's units, with the "+" the pump's home screen shows before them. On a pump whose gauge says
    /// empty, "0 U" whatever the level.
    public var reservoir: Value {
        let shown = cartridge
        return value(pump.reservoirUnits, window: freshness.pumpStatusStaleAfter) { shown.text($0) }
    }

    /// The cartridge is low (`CartridgeShown.isLow`).
    public var reservoirIsLow: Bool { cartridge.isLow }

    /// The gauge's word for the cartridge ("Low", "Empty"), or nil while it says neither.
    public var cartridgeStatus: String? { cartridge.status }

    /// How full the cartridge is, 0 to 1, for drawing a gauge: on a model whose cartridge size is known, while
    /// the level is current. Only for drawing; low and empty come from the pump.
    public var cartridgeFill: Double? {
        guard let full = pump.capabilities.cartridgeFullScaleUnits, full > 0,
            let units = cartridge.units
        else { return nil }
        return min(1, max(0, units / full))
    }

    public var battery: PumpBattery? { pump.battery?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now) }
    public var batteryIsStale: Bool { pump.battery != nil && battery == nil }

    public var basal: Value {
        value(pump.basalDeliveryState, window: freshness.pumpStatusStaleAfter) {
            switch $0 {
            case .suspended: return "Stopped"
            case .basalIQSuspended: return "Paused"
            case .active(let rate), .tempRate(let rate, _): return String(format: "%.2f U/hr", rate)
            }
        }
    }

    public var isSuspended: Bool {
        pump.basalDeliveryState?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now) == .suspended
    }

    /// Basal-IQ has stopped basal for a predicted low; boluses still go.
    public var isBasalIQSuspended: Bool {
        pump.basalDeliveryState?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now) == .basalIQSuspended
    }

    /// A temp rate set on the pump, named for the basal's label with its percent once read ("Temp rate
    /// 150%"), or nil when the pump shows none.
    public var tempRate: String? {
        guard
            case .tempRate(_, let percent) = pump.basalDeliveryState?.valueIfFresh(
                within: freshness.pumpStatusStaleAfter, now: now)
        else { return nil }
        return percent.map { "Temp rate \($0)%" } ?? "Temp rate"
    }

    /// A temp rate's time left ("25 min left"), when the pump reports its end and it hasn't passed.
    public var tempRateTimeLeft: String? {
        guard tempRate != nil,
            let rate = pump.tempRate?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now),
            let ends = rate?.endsAt
        else { return nil }
        let minutes = Int((ends.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes > 0 else { return nil }
        return minutes < 60 ? "\(minutes) min left" : "\(minutes / 60) h \(minutes % 60) min left"
    }

    /// The pump's own clock as it reads now ("10:42 AM"), with how far it is from the phone's when that's a
    /// minute or more, on a pump whose plan keeps it. Its clock keeps local time with no time zone, so it is
    /// shown as the pump would show it, not converted. `timeZone` is the phone's, as the screen shows times.
    public func pumpClock(in timeZone: TimeZone) -> String? {
        guard readPlan.recordsPumpClock,
            let read = pump.pumpTime, !read.isStale(after: freshness.settingsStatusStaleAfter, now: now),
            let age = read.age(now: now)
        else { return nil }
        let pumpNow = TimeInterval(read.value) + age
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        let shown = Self.tandemEpoch.addingTimeInterval(pumpNow).formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, timeZone: utc))
        let phoneLocal = now.timeIntervalSince(Self.tandemEpoch) + TimeInterval(timeZone.secondsFromGMT(for: now))
        let minutes = Int(((pumpNow - phoneLocal) / 60).rounded())
        guard abs(minutes) >= 1 else { return shown }
        let off = abs(minutes)
        let amount =
            off < 60 ? "\(off) min" : off < 24 * 60 ? "\(off / 60) h \(off % 60) min" : "\(off / (24 * 60)) days"
        return "\(shown) · \(amount) \(minutes < 0 ? "behind" : "ahead of") the phone"
    }

    /// Minutes after midnight by the pump's own wall clock now, for placing its profile's segments; nil before a
    /// fresh read of its clock on a pump whose plan keeps it.
    public var pumpMinuteOfDay: Int? {
        guard readPlan.recordsPumpClock,
            let read = pump.pumpTime, !read.isStale(after: freshness.settingsStatusStaleAfter, now: now),
            let age = read.age(now: now)
        else { return nil }
        let seconds = Int(TimeInterval(read.value) + age)
        return (seconds % 86_400) / 60
    }

    /// Minutes after Monday's midnight by the pump's own wall clock now, for its sleep schedules; nil as
    /// `pumpMinuteOfDay`. Its clock's start, 2008-01-01, was a Tuesday.
    public var pumpMinuteOfWeek: Int? {
        guard let minute = pumpMinuteOfDay, let read = pump.pumpTime, let age = read.age(now: now) else { return nil }
        let days = Int(TimeInterval(read.value) + age) / 86_400
        return ((days + 1) % 7) * 1440 + minute
    }

    /// The pump's clock starts at 2008-01-01 00:00, in its own local time.
    static let tandemEpoch = Date(timeIntervalSince1970: 1_199_145_600)

    /// The CGM session on a pump with no screen: its sensor, and its time left where it applies.
    public var cgmSession: String? {
        guard let active = cgmSessionActive else { return nil }
        guard active else { return "No session" }
        let sensor: String? =
            switch pump.cgmSession?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)?.sensor {
            case .g6?: "Dexcom G6"
            case .g7?: "Dexcom G7"
            case .libre2?: "Libre 2"
            default: nil
            }
        let left = sensorTimeRemaining.map { [Self.expired, Self.endingSoon].contains($0) ? $0 : "\($0) left" }
        return [sensor ?? "Active", left].compactMap { $0 }.joined(separator: " · ")
    }

    /// The pump's max bolus setting: its own read where the plan reads it, else the calculator's.
    public var maxBolusSetting: String? {
        if let units = pump.maxBolusUnits?.value { return String(format: "%.1f U", units) }
        return maxBolus.isKnown ? maxBolus.text : nil
    }

    /// The pump's alert snooze ("Off", "20 min"), on a pump that reports it; a setting, shown while known.
    public var alertSnooze: String? {
        pump.alertSnooze.map { $0.value.enabled ? "\($0.value.minutes) min" : "Off" }
    }

    /// The pump's max basal limit, shown while known at all (a setting).
    public var maxBasal: String? { pump.maxBasalUnitsPerHour.map { String(format: "%.2f U/hr", $0.value) } }

    /// On the settings reads' window: Control-IQ is read every 10 minutes when no notice brings it.
    public var controlIQ: ControlIQStatus? {
        pump.controlIQ?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    public var controlIQText: Value {
        value(pump.controlIQ, window: freshness.settingsStatusStaleAfter) {
            guard $0.isEnabled else { return "Off" }
            switch $0.activity {
            case .normal: return "On"
            case .sleep: return "Sleep"
            case .exercise: return "Exercise"
            }
        }
    }

    /// On the settings reads' window, like Control-IQ: the CGM session is read every 10 minutes too.
    public var cgmSessionActive: Bool? {
        pump.cgmSessionActive?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    /// The time left of insulin action ("1 h 30 m left"), when the pump reports it (the Mudaliar IOB model
    /// only) and the IOB beside it is current; aged from the reading, and nil once it has run out.
    public var insulinActionLeft: String? {
        guard let left = pump.insulinActionTimeLeft, insulinOnBoard.isKnown, !insulinOnBoard.isStale,
            let value = left.valueIfFresh(within: freshness.insulinOnBoardStaleAfter, now: now),
            let age = left.age(now: now)
        else { return nil }
        let minutes = Int((value - age) / 60)
        guard minutes > 0 else { return nil }
        return minutes < 60 ? "\(minutes) m left" : "\(minutes / 60) h \(minutes % 60) m left"
    }

    private var statusIcons: PumpStatusIcons? {
        pump.statusIcons?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
    }

    /// The pump's home screen shows a bolus or an automatic bolus running.
    public var bolusMark: String? {
        switch statusIcons?.bolus {
        case .bolus: return "Bolus running"
        case .autoBolus: return "Auto-bolus running"
        case nil: return nil
        }
    }

    /// The pump's home screen shows the transmitter out of range or a calibration due.
    public var cgmMark: String? {
        guard let icons = statusIcons else { return nil }
        if icons.transmitter == .outOfRange { return "Transmitter out of range" }
        return icons.calibrationDue ? "Calibrate" : nil
    }

    /// The CGM session's times, while the pump says a session is running.
    private var cgmSessionTimes: PumpCGMSessionTimes? {
        guard cgmSessionActive == true else { return nil }
        return pump.cgmSessionTimes?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    /// When the sensor started ("3 d ago"), or nil to leave the row out.
    public var sensorStarted: String? { cgmSessionTimes?.sensorStarted.map { age($0) } }

    /// When the CGM was last calibrated ("5 h ago"), or nil to leave the row out.
    public var lastCalibration: String? { cgmSessionTimes?.lastCalibration.map { age($0) } }

    /// The CGM session's time left, for a G7 or a Libre 2 while the reading is current: whole days rounded up from a
    /// day; under a day "< N hr"; in a G7's grace period "< N hr", "< 1 hr" or "< 30 min". `nil` to leave the row out
    /// (no session, or stale). A G6's is worked out from its start (`g6TimeRemaining`).
    public var sensorTimeRemaining: String? {
        if let estimate = g6TimeRemaining { return estimate }
        guard let session = pump.cgmSession, !session.isStale(after: freshness.settingsStatusStaleAfter, now: now),
            let end = pump.cgmSessionEnd
        else { return nil }
        let left = Int(end.timeIntervalSince(now).rounded(.down))
        guard left > 0 else { return Self.expired }
        let day = 86400
        if left >= day {
            let days = left / day + (left % day > 0 ? 1 : 0)
            return days == 1 ? "1 day" : "\(days) days"
        }
        let hours = left / 3600
        if session.value.gracePeriod {
            if hours >= 1 { return "< \(hours + 1) hr (grace period)" }
            return left > 1800 ? "< 1 hr (grace period)" : "< 30 min (grace period)"
        }
        return "< \(hours + (hours % 2 == 0 ? 2 : 1)) hr"
    }

    /// About how long a running G6 has left, rounded up: 10 days from when the pump says it started, as the bedtime check
    /// counts it. Never the time the pump reports for one, which isn't checked. Display only.
    private var g6TimeRemaining: String? {
        guard
            pump.cgmSession?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)?.sensor == .g6,
            let started = cgmSessionTimes?.sensorStarted
        else { return nil }
        let left = started.addingTimeInterval(BedtimeCheck.shortestSensorSession).timeIntervalSince(now)
        guard left > 0 else { return Self.endingSoon }
        let days = Int((left / 86400).rounded(.up))
        return left >= 86400
            ? "about \(days) day\(days == 1 ? "" : "s")" : "about \(Int((left / 3600).rounded(.up))) hr"
    }

    private static let expired = "Expired"
    /// The pump still runs a G6 past its 10 days.
    private static let endingSoon = "Ending soon"

    /// A G6 transmitter's battery, while current; `nil` for any other sensor.
    public var transmitterBattery: String? {
        guard let session = pump.cgmSession?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now),
            session.sensor == .g6
        else { return nil }
        switch session.transmitterBattery {
        case .ok: return "OK"
        case .error: return "Error"
        case .expired: return "Expired"
        case .outOfRange: return "Out of range"
        case .unavailable, nil: return nil
        }
    }

    /// The pump's low-insulin alert level; a setting, so it's shown while known at all.
    public var lowInsulinAlert: String? {
        pump.pumpSettings.map { "\($0.value.lowInsulinThresholdUnits) U" }
    }

    /// The pump's Auto-Off: "Off", or its time.
    public var autoOff: String? {
        pump.pumpSettings.map { $0.value.autoOffEnabled ? "\($0.value.autoOffHours) h" : "Off" }
    }

    /// Tonight's Control-IQ Sleep schedule ("10:00 PM–7:00 AM"), "Off" with none on, or "Not tonight".
    public var sleepSchedule: String? {
        guard let schedules = pump.sleepSchedules?.value else { return nil }
        let on = schedules.filter(\.enabled)
        guard !on.isEmpty else { return "Off" }
        let calendar = Calendar.autoupdatingCurrent
        let evening = calendar.component(.hour, from: now) < 12 ? now.addingTimeInterval(-86400) : now
        guard let tonight = on.first(where: { $0.starts(on: evening, calendar: calendar) }) else {
            return "Not tonight"
        }
        return "\(Self.clock(tonight.startMinutes))–\(Self.clock(tonight.endMinutes))"
    }

    /// A time of day by the pump's clock, which has no time zone: the minutes are shown as they are, so neither the
    /// phone's zone nor a change to summer time moves them.
    static func clock(_ minutes: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        return Date(timeIntervalSince1970: TimeInterval((minutes % 1440) * 60)).formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: utc))
    }

    /// The newer of the pump's status and its history (`LastBolus`), so a bolus given on the pump's own
    /// screen shows once its history is synced.
    public var lastBolus: Value {
        guard let b = LastBolus.newest(status: pump.lastBolus?.value, history: historyBolus) else { return .unknown }
        return Value(text: "\(formatUnits(b.units)) · \(age(b.at))", isKnown: true, isStale: false)
    }

    private var calculator: Observed<BolusCalculatorSettings>? { pump.bolusCalculator }

    public var carbRatio: Value {
        // With carbs off the pump's ratio isn't used, and what it reports then isn't known.
        value(calculator, window: freshness.therapyStaleAfter) {
            $0.carbsOff ? "Carbs off" : String(format: "%.0f g/U", $0.carbRatio)
        }
    }

    public var correctionFactor: Value {
        value(calculator, window: freshness.therapyStaleAfter) {
            let v = unit.format(mgdl: $0.correctionFactor)
            return showUnitLabels ? "\(v) mg/dL/U" : v
        }
    }

    public var target: Value {
        value(calculator, window: freshness.therapyStaleAfter) {
            let v = unit.format(mgdl: $0.targetMgdl)
            return showUnitLabels ? "\(v) mg/dL" : v
        }
    }

    /// The pump's max bolus; a setting, so it's shown while known at all.
    public var maxBolus: Value {
        guard let c = calculator else { return .unknown }
        return Value(text: String(format: "%.1f U", c.value.maxBolusUnits), isKnown: true, isStale: false)
    }

    /// `nil` while none is known, so the row is hidden.
    public var autoCorrection: String? { lastAutoCorrection.map { age($0) } }

    /// The Details card's rows: every one chosen, in order. One with no value yet says so rather than going missing,
    /// which would look as if the choice hadn't been taken.
    public func details(_ order: [String], in timeZone: TimeZone = .current) -> [(field: DetailsField, value: String)] {
        order.filter(DetailsField.allIDs.contains).compactMap(DetailsField.init(rawValue:))
            .map { ($0, detail($0, in: timeZone) ?? Self.unknown) }
    }

    /// The phone shows what a pump with no screen of its own can't: more of the cartridge and the CGM session.
    private var phoneIsDisplay: Bool { pump.capabilities.controls == .phoneIsDisplay }

    /// A Details row's value, or `nil` while none is known.
    public func detail(_ field: DetailsField, in timeZone: TimeZone = .current) -> String? {
        switch field {
        case .iob: return insulinOnBoard.text + (insulinActionLeft.map { " · \($0)" } ?? "")
        case .reservoir:
            return [reservoir.text, phoneIsDisplay ? cartridgeStatus : nil].compactMap { $0 }.joined(separator: " · ")
        case .battery:
            guard let battery else { return Self.unknown }
            return "\(battery.percent)%" + (battery.isCharging == true ? " · charging" : "")
        case .cgm where phoneIsDisplay: return cgmSession
        case .cgm: return cgmSessionActive.map { $0 ? "Active" : "Inactive" } ?? Self.unknown
        case .lastBolus: return lastBolus.isKnown ? lastBolus.text : nil
        case .carbRatio: return carbRatio.text
        case .isf: return correctionFactor.text
        case .target: return target.text
        case .maxBolus: return maxBolus.text
        case .autoCorrection: return autoCorrection
        case .sensorStarted: return sensorStarted
        case .lastCalibration: return lastCalibration
        case .sensorTimeRemaining: return sensorTimeRemaining
        case .transmitterBattery: return transmitterBattery
        case .lowInsulinAlert: return lowInsulinAlert
        case .autoOff: return autoOff
        case .sleepSchedule: return sleepSchedule
        case .basal: return [basal.text, tempRate, tempRateTimeLeft].compactMap { $0 }.joined(separator: " · ")
        case .controlIQ: return controlIQText.text
        case .pumpTime: return pumpClock(in: timeZone)
        case .alerts, .version: return nil
        }
    }
}
