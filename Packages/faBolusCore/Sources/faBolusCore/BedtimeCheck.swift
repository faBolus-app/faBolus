import Foundation

/// What starts the bedtime check, when the user wakes, and what it looks at. Read only toward the pump:
/// the check reads values faBolus already holds and never sends anything.
public struct BedtimeCheckSettings: Sendable, Hashable, Codable {
    /// What starts the check. Any combination; the user is warned at most once a night however many fire.
    public enum Trigger: String, Sendable, Hashable, Codable, CaseIterable {
        /// The pump's Control-IQ Sleep activity starting, by its schedule or by hand.
        case controlIQSleep
        /// An iOS Focus whose faBolus filter has "Bedtime check" on turning on.
        case focus
        /// A time of day.
        case time
    }

    public var triggers: Set<Trigger>
    /// The time trigger's time, minutes after midnight.
    public var bedtimeMinutes: Int
    /// When the user gets up, minutes after midnight: the night the check looks over ends then.
    public var wakeMinutes: Int
    /// What started the check when it was last turned off.
    private var lastTriggers: Set<Trigger> = []
    public var checksInsulin: Bool
    public var checksBattery: Bool
    public var checksCGM: Bool
    /// Look at the pump's Auto-Off: whether it would alarm before the wake time.
    public var checksAutoOff: Bool
    /// The wake time is the end of tonight's Control-IQ Sleep schedule, when the pump has one on.
    public var wakeFollowsSleepSchedule: Bool
    /// Say so when nothing needs doing. Off by default: with nothing to do, nothing is sent.
    public var sendsAllClear: Bool
    /// The battery level the pump's low-power alert is taken to come at, percent: faBolus doesn't read the
    /// pump's own (ASSUMPTIONS #46).
    public var lowBatteryPercent: Int

    public static let lowBatteryRange = 10...50
    public static let defaultLowBatteryPercent = 25

    public init(
        triggers: Set<Trigger> = [], bedtimeMinutes: Int = 22 * 60, wakeMinutes: Int = 7 * 60,
        checksInsulin: Bool = true, checksBattery: Bool = true, checksCGM: Bool = true, checksAutoOff: Bool = true,
        wakeFollowsSleepSchedule: Bool = true, sendsAllClear: Bool = false,
        lowBatteryPercent: Int = BedtimeCheckSettings.defaultLowBatteryPercent
    ) {
        self.triggers = triggers
        self.bedtimeMinutes = Self.clampedMinutes(bedtimeMinutes)
        self.wakeMinutes = Self.clampedMinutes(wakeMinutes)
        self.checksInsulin = checksInsulin
        self.checksBattery = checksBattery
        self.checksCGM = checksCGM
        self.checksAutoOff = checksAutoOff
        self.wakeFollowsSleepSchedule = wakeFollowsSleepSchedule
        self.sendsAllClear = sendsAllClear
        self.lowBatteryPercent = Self.clampedBattery(lowBatteryPercent)
    }

    static func clampedBattery(_ p: Int) -> Int { min(max(p, lowBatteryRange.lowerBound), lowBatteryRange.upperBound) }

    /// The Sleep schedule the wake time follows tonight: the first one on that starts on the day of the
    /// night under way or next (before noon, the night started the day before). `nil` when the setting is
    /// off or no schedule starts that day.
    public func followedSchedule(_ schedules: [ControlIQSleepSchedule]?, now: Date, calendar: Calendar)
        -> ControlIQSleepSchedule?
    {
        guard wakeFollowsSleepSchedule, let schedules else { return nil }
        let evening = calendar.component(.hour, from: now) < 12 ? now.addingTimeInterval(-86400) : now
        return schedules.first { $0.starts(on: evening, calendar: calendar) && $0.endMinutes != $0.startMinutes }
    }

    /// These settings with the wake time from tonight's Sleep schedule, when it follows one.
    public func resolved(sleepSchedules: [ControlIQSleepSchedule]?, now: Date, calendar: Calendar)
        -> BedtimeCheckSettings
    {
        var s = self
        if let schedule = followedSchedule(sleepSchedules, now: now, calendar: calendar) {
            s.wakeMinutes = Self.clampedMinutes(schedule.endMinutes)
        }
        return s
    }

    /// The check runs only when something can start it. Turning it off keeps what started it for when it is turned on
    /// again; the first time, that is the set time, which needs nothing else set up.
    public var isOn: Bool {
        get { !triggers.isEmpty }
        set {
            guard newValue != isOn else { return }
            if newValue {
                triggers = lastTriggers.isEmpty ? [.time] : lastTriggers
            } else {
                lastTriggers = triggers
                triggers = []
            }
        }
    }

    /// Lets `trigger` start the check, or not. Taking away the last one turns the check off.
    public mutating func setTrigger(_ trigger: Trigger, on: Bool) {
        if on {
            triggers.insert(trigger)
        } else if triggers == [trigger] {
            isOn = false
        } else {
            triggers.remove(trigger)
        }
    }

    static func clampedMinutes(_ m: Int) -> Int { ((m % 1440) + 1440) % 1440 }

    // Each field decodes on its own and falls back to its default, so a setting added by a later build, or
    // a damaged value, never loses the rest.
    private enum CodingKeys: String, CodingKey {
        case triggers, bedtimeMinutes, wakeMinutes, checksInsulin, checksBattery, checksCGM, checksAutoOff
        case wakeFollowsSleepSchedule, sendsAllClear, lowBatteryPercent, lastTriggers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BedtimeCheckSettings()
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let raw: [String] = field(.triggers, [])
        triggers = Set(raw.compactMap(Trigger.init(rawValue:)))
        let last: [String] = field(.lastTriggers, [])
        lastTriggers = Set(last.compactMap(Trigger.init(rawValue:)))
        bedtimeMinutes = Self.clampedMinutes(field(.bedtimeMinutes, d.bedtimeMinutes))
        wakeMinutes = Self.clampedMinutes(field(.wakeMinutes, d.wakeMinutes))
        checksInsulin = field(.checksInsulin, d.checksInsulin)
        checksBattery = field(.checksBattery, d.checksBattery)
        checksCGM = field(.checksCGM, d.checksCGM)
        checksAutoOff = field(.checksAutoOff, d.checksAutoOff)
        wakeFollowsSleepSchedule = field(.wakeFollowsSleepSchedule, d.wakeFollowsSleepSchedule)
        sendsAllClear = field(.sendsAllClear, d.sendsAllClear)
        lowBatteryPercent = Self.clampedBattery(field(.lowBatteryPercent, d.lowBatteryPercent))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(triggers.map(\.rawValue).sorted(), forKey: .triggers)
        try c.encode(lastTriggers.map(\.rawValue).sorted(), forKey: .lastTriggers)
        try c.encode(bedtimeMinutes, forKey: .bedtimeMinutes)
        try c.encode(wakeMinutes, forKey: .wakeMinutes)
        try c.encode(checksInsulin, forKey: .checksInsulin)
        try c.encode(checksBattery, forKey: .checksBattery)
        try c.encode(checksCGM, forKey: .checksCGM)
        try c.encode(checksAutoOff, forKey: .checksAutoOff)
        try c.encode(wakeFollowsSleepSchedule, forKey: .wakeFollowsSleepSchedule)
        try c.encode(sendsAllClear, forKey: .sendsAllClear)
        try c.encode(lowBatteryPercent, forKey: .lowBatteryPercent)
    }
}

/// What the check reads. Every value keeps its own measurement time, and the check judges each by it.
public struct BedtimeCheckInputs: Sendable {
    public var pump: PumpState
    /// The pump's basal changes over the same hours of the night before (`BedtimeCheck.historyWindow`), with
    /// the rate in effect at its start.
    public var deliveryChanges: [DeliveryChange]
    /// The boluses the pump delivered over those hours, Control-IQ's automatic ones included.
    public var boluses: [BolusMarker]
    /// The battery readings faBolus recorded, oldest first, from which its drain is measured.
    public var batteryLog: [BatterySample]
    public var freshness: FreshnessThresholds

    public init(
        pump: PumpState, deliveryChanges: [DeliveryChange] = [], boluses: [BolusMarker] = [],
        batteryLog: [BatterySample] = [], freshness: FreshnessThresholds = .standard
    ) {
        self.pump = pump
        self.deliveryChanges = deliveryChanges
        self.boluses = boluses
        self.batteryLog = batteryLog
        self.freshness = freshness
    }
}

/// One pump battery reading faBolus recorded, at its measurement time.
public struct BatterySample: Sendable, Hashable, Codable {
    public var at: Date
    public var percent: Int
    /// `nil` when the pump didn't say (a V1 reply).
    public var charging: Bool?

    public init(at: Date, percent: Int, charging: Bool?) {
        self.at = at
        self.percent = percent
        self.charging = charging
    }

    /// `log` with `reading` added, as faBolus keeps it: a reading is added when its percent or charging state
    /// differs from the last one's, or half an hour after it (so a flat stretch has its length); readings
    /// older than `keep` go. A reading older than the last one kept is dropped.
    public static func adding(_ reading: Observed<PumpBattery>, to log: [BatterySample], keep: TimeInterval = 48 * 3600)
        -> [BatterySample]
    {
        let sample = BatterySample(
            at: reading.agedFrom, percent: reading.value.percent, charging: reading.value.isCharging)
        var out = log
        if let last = out.last {
            guard sample.at > last.at else { return log }
            let changed = sample.percent != last.percent || sample.charging != last.charging
            guard changed || sample.at.timeIntervalSince(last.at) >= 1800 else { return log }
        }
        out.append(sample)
        let oldest = sample.at.addingTimeInterval(-keep)
        out.removeAll { $0.at < oldest }
        return out
    }

    /// The drain over `range` from `log`, percent an hour: the drops between consecutive readings neither of
    /// which is on the charger, over the time those spans cover. A rise (a charge between readings) is no
    /// drain and is left out with its span. `nil` when the spans cover less than `minimumSpan`.
    public static func drainPerHour(_ log: [BatterySample], in range: ClosedRange<Date>, minimumSpan: TimeInterval)
        -> Double?
    {
        let inRange = log.filter { range.contains($0.at) }.sorted { $0.at < $1.at }
        var drop = 0.0
        var span: TimeInterval = 0
        for (a, b) in zip(inRange, inRange.dropFirst()) where a.charging != true && b.charging != true {
            guard b.percent <= a.percent else { continue }
            drop += Double(a.percent - b.percent)
            span += b.at.timeIntervalSince(a.at)
        }
        guard span >= minimumSpan, span > 0 else { return nil }
        return drop / (span / 3600)
    }
}

/// One thing likely to alert overnight that the user can deal with now.
public enum BedtimeIssue: Sendable, Hashable {
    /// The pump's insulin or battery hasn't been read within the pump-status window, or its running CGM
    /// session within the settings reads' window, so they can't be checked. `since` is the newest of the stale readings, `nil` when none was ever read.
    case notRead(insulin: Bool, battery: Bool, cgm: Bool = false, since: Date?)
    /// The cartridge reads 0 U.
    case cartridgeEmpty
    /// The cartridge is at or below the pump's low-insulin level already.
    case insulinLow(units: Double, lowLevel: Double)
    /// At the overnight rate, the cartridge reaches the low-insulin level before the wake time.
    case insulinWillGoLow(units: Double, lowLevel: Double, at: Date, unitsPerHour: Double)
    /// At the overnight rate, the cartridge runs out before the wake time.
    case insulinWillRunOut(units: Double, at: Date, unitsPerHour: Double)
    /// The battery is at or near the level its low-power alert is taken to come at (`alertPercent`).
    case batteryLow(percent: Int, alertPercent: Int)
    /// At the overnight drain, percent an hour (measured from recorded readings, or the fixed rate), the
    /// battery reaches that level before the wake time.
    case batteryWillGoLow(percent: Int, byWake: Int, alertPercent: Int, perHour: Double, measured: Bool)
    /// The pump is showing a CGM alert that says the sensor or its session is ending.
    case sensorEnding(alertTitle: String)
    /// The CGM session ends before the wake time: by the time left the pump reports (`known`), or for a
    /// sensor of unknown type, as a 10-day sensor started when the pump says would.
    case sensorEnds(at: Date, known: Bool)
    /// A G6 transmitter whose battery the pump reports expired or in error.
    case transmitterBattery(PumpCGMSession.TransmitterBattery)
    /// Auto-Off is on with a time shorter than the night: with no button pressed it alarms before morning.
    case autoOff(hours: Int)
}

/// The check's result for one night.
public struct BedtimeReport: Sendable, Hashable {
    public var issues: [BedtimeIssue]
    public var wake: Date
    /// The overnight insulin rate assumed, units an hour, margin included; `nil` when none could be worked
    /// out.
    public var overnightUnitsPerHour: Double?
    public init(issues: [BedtimeIssue], wake: Date, overnightUnitsPerHour: Double? = nil) {
        self.issues = issues
        self.wake = wake
        self.overnightUnitsPerHour = overnightUnitsPerHour
    }
}

/// The bedtime check: from what faBolus last read, what is likely to alert before the wake time that the
/// user can prevent now. Pure, and read only: it never asks the pump for anything.
///
/// It warns rather than stays quiet when unsure: the overnight insulin rate is the higher of the rate the
/// pump delivers now and what it delivered over the same hours last night, plus a margin; the battery is
/// taken to drain faster than the advertised battery life implies. A value not read within the pump-status
/// window isn't projected: the check says it couldn't read it.
public enum BedtimeCheck {
    /// Added to the overnight insulin rate: Control-IQ can deliver more than last night or the rate now.
    public static let insulinMargin = 0.25
    /// The battery drain assumed overnight when faBolus hasn't recorded enough to measure it, percent an hour
    /// (ASSUMPTIONS #46): about 2.8 days from full, faster than the advertised "up to 7 days", because a
    /// phone holding the link and a CGM add to it.
    public static let batteryDrainPercentPerHour = 1.5
    /// Added to a measured drain, as to the insulin rate: a night can drain faster than the hours measured.
    public static let batteryMargin = 0.25
    /// The recent drain is measured over the last this long, and counts with at least `recentBatteryMinimum`
    /// of it off the charger.
    public static let recentBatteryWindow: TimeInterval = 6 * 3600
    public static let recentBatteryMinimum: TimeInterval = 2 * 3600
    /// A battery this close above the low-power level is "near" it already.
    public static let nearLowPowerMargin = 5
    /// The shortest CGM session the pump runs (a Dexcom G6 or G7), which the sensor's start is aged by when
    /// the pump gives no time left (a G6, or a sensor type faBolus doesn't know). A longer session ends
    /// later than this says.
    public static let shortestSensorSession: TimeInterval = 10 * 86400
    /// History counts only when it covers at least this share of last night's hours.
    public static let historyCoverage = 0.5
    /// The pump's CGM alerts that say a sensor or its session ends soon, by pumpX2's CGMAlertStatus names:
    /// sensor expiring (12, 22), sensor expired (13), grace period started (31) and ending soon (32).
    public static let sensorEndingCGMAlerts: Set<Int> = [12, 13, 22, 31, 32]
    /// The same from the pump's alert bits: sensor expiring (22).
    public static let sensorEndingAlerts: Set<Int> = [22]

    /// The same clock hours of the night before, for the history the overnight rate is taken from: a day
    /// back by the calendar, so a change to or from summer time doesn't shift them.
    public static func historyWindow(now: Date, wake: Date, calendar: Calendar = .autoupdatingCurrent)
        -> ClosedRange<Date>
    {
        func dayBefore(_ d: Date) -> Date {
            calendar.date(byAdding: .day, value: -1, to: d) ?? d.addingTimeInterval(-86400)
        }
        let from = dayBefore(now)
        return from...max(from, dayBefore(max(now, wake)))
    }

    public static func report(
        _ inputs: BedtimeCheckInputs, settings: BedtimeCheckSettings, now: Date, wake: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> BedtimeReport {
        let pump = inputs.pump
        let window = inputs.freshness.pumpStatusStaleAfter
        var issues: [BedtimeIssue] = []
        let rate =
            settings.checksInsulin ? overnightUnitsPerHour(inputs, now: now, wake: wake, calendar: calendar) : nil
        func fresh<T>(_ o: Observed<T>?) -> Observed<T>? {
            o.flatMap { $0.isStale(after: window, now: now) ? nil : $0 }
        }
        // The CGM status comes with the settings reads, every 10 minutes: it ages on their window.
        let sessionWindow = inputs.freshness.settingsStatusStaleAfter
        func freshSession<T>(_ o: Observed<T>?) -> Observed<T>? {
            o.flatMap { $0.isStale(after: sessionWindow, now: now) ? nil : $0 }
        }

        let reservoir = fresh(pump.reservoirUnits)
        let battery = fresh(pump.battery)
        // The CGM session's values count only while current: the sensor may have been changed on the pump
        // since an older reading. A session last known running that hasn't been read since can't be checked.
        let sessionActive = freshSession(pump.cgmSessionActive)
        let cgmUnread = settings.checksCGM && sessionActive == nil && pump.cgmSessionActive?.value == true
        let insulinUnread = settings.checksInsulin && reservoir == nil
        let batteryUnread = settings.checksBattery && battery == nil
        if insulinUnread || batteryUnread || cgmUnread {
            let stale = [
                insulinUnread ? pump.reservoirUnits?.agedFrom : nil, batteryUnread ? pump.battery?.agedFrom : nil,
                cgmUnread ? pump.cgmSessionActive?.agedFrom : nil
            ]
            issues.append(
                .notRead(
                    insulin: insulinUnread, battery: batteryUnread, cgm: cgmUnread,
                    since: stale.compactMap { $0 }.max()))
        }

        if settings.checksInsulin, let reservoir {
            // 0 when the gauge read with the level says empty (a Mobi), as every screen shows it.
            let units = CartridgeShown.levelAsRead(
                reservoir, gauge: pump.cartridgeGauge, lowFrom: pump.capabilities.readPlan.cartridgeLow)
            // The pump's low-insulin alert level from its settings, else the level InsulinStatus reports, below
            // which the cartridge counts as low (ASSUMPTIONS #35 and #46). A setting, so its age doesn't
            // matter; without either only running out is checked.
            let lowLevel =
                pump.pumpSettings.map { Double($0.value.lowInsulinThresholdUnits) }?.nonZeroPositive
                ?? pump.insulinLowThresholdUnits?.value.nonZeroPositive
            if units <= 0 {
                issues.append(.cartridgeEmpty)
            } else if let lowLevel, units <= lowLevel {
                issues.append(.insulinLow(units: units, lowLevel: lowLevel))
            } else if let rate, rate > 0 {
                let from = reservoir.agedFrom
                let runsOut = from.addingTimeInterval(units / rate * 3600)
                if runsOut < wake {
                    issues.append(.insulinWillRunOut(units: units, at: runsOut, unitsPerHour: rate))
                } else if let lowLevel {
                    let goesLow = from.addingTimeInterval((units - lowLevel) / rate * 3600)
                    if goesLow < wake {
                        issues.append(
                            .insulinWillGoLow(units: units, lowLevel: lowLevel, at: goesLow, unitsPerHour: rate))
                    }
                }
            }
        }

        // A pump on its charger is left alone: it won't run down overnight.
        if settings.checksBattery, let battery, battery.value.isCharging != true {
            let percent = battery.value.percent
            let low = settings.lowBatteryPercent
            let drain = overnightBatteryDrain(inputs, now: now, wake: wake, calendar: calendar)
            let hours = max(0, wake.timeIntervalSince(battery.agedFrom)) / 3600
            let byWake = Int((Double(percent) - drain.perHour * hours).rounded(.down))
            if percent <= low + nearLowPowerMargin {
                issues.append(.batteryLow(percent: percent, alertPercent: low))
            } else if byWake <= low {
                issues.append(
                    .batteryWillGoLow(
                        percent: percent, byWake: max(0, byWake), alertPercent: low, perHour: drain.perHour,
                        measured: drain.measured))
            }
        }

        if settings.checksCGM {
            // The pump's alerts come on its notices, so while the link is up the last list is the pump's now;
            // with the link down it counts only within the window.
            let alerts = pump.link.isConnected ? pump.alerts : fresh(pump.alerts)
            let ending = (alerts?.value ?? []).first {
                switch $0.kind {
                case .cgmAlert: sensorEndingCGMAlerts.contains($0.id)
                case .alert: sensorEndingAlerts.contains($0.id)
                case .alarm, .reminder: false
                }
            }
            let current = freshSession(pump.cgmSession)
            let session = current?.value
            let reportedEnd = current.flatMap { s in
                s.value.shownSecondsRemaining.map { s.agedFrom.addingTimeInterval($0) }
            }
            if let ending {
                issues.append(.sensorEnding(alertTitle: ending.title))
            } else if let ends = reportedEnd {
                // The time left the pump reports, for a sensor it is shown for (`shownSecondsRemaining`).
                if ends > now, ends < wake { issues.append(.sensorEnds(at: ends, known: true)) }
            } else if session.map({ $0.sensor == .g6 || $0.sensor == .none || $0.sensor.isUnknown }) ?? true,
                sessionActive?.value == true, let started = freshSession(pump.cgmSessionTimes)?.value.sensorStarted
            {
                let ends = started.addingTimeInterval(shortestSensorSession)
                if ends > now, ends < wake { issues.append(.sensorEnds(at: ends, known: false)) }
            }
            if session?.sensor == .g6, let battery = session?.transmitterBattery,
                battery == .expired || battery == .error
            {
                issues.append(.transmitterBattery(battery))
            }
        }

        // Auto-Off alarms after its time with no button pressed on the pump (ASSUMPTIONS #46).
        if settings.checksAutoOff, let pumpSettings = pump.pumpSettings?.value, pumpSettings.autoOffEnabled,
            pumpSettings.autoOffHours > 0, TimeInterval(pumpSettings.autoOffHours) * 3600 < wake.timeIntervalSince(now)
        {
            issues.append(.autoOff(hours: pumpSettings.autoOffHours))
        }
        return BedtimeReport(issues: issues, wake: wake, overnightUnitsPerHour: rate)
    }

    /// The battery drain assumed overnight, percent an hour: the faster of what faBolus measured over the same
    /// hours last night and over the last hours off the charger, plus a margin (`measured`), or the fixed
    /// rate when it has recorded too little of either.
    public static func overnightBatteryDrain(
        _ inputs: BedtimeCheckInputs, now: Date, wake: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> (perHour: Double, measured: Bool) {
        let lastNight = historyWindow(now: now, wake: wake, calendar: calendar)
        let span = lastNight.upperBound.timeIntervalSince(lastNight.lowerBound)
        let rates = [
            BatterySample.drainPerHour(inputs.batteryLog, in: lastNight, minimumSpan: span * historyCoverage),
            BatterySample.drainPerHour(
                inputs.batteryLog, in: now.addingTimeInterval(-recentBatteryWindow)...now,
                minimumSpan: recentBatteryMinimum)
        ].compactMap { $0 }
        guard let fastest = rates.max() else { return (batteryDrainPercentPerHour, false) }
        return (fastest * (1 + batteryMargin), true)
    }

    /// The insulin rate assumed overnight, units an hour, margin included: the higher of the rate the pump
    /// delivers now (while current) and what it delivered over the same hours last night, basal and boluses
    /// together. `nil` when neither is known.
    public static func overnightUnitsPerHour(
        _ inputs: BedtimeCheckInputs, now: Date, wake: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> Double? {
        let rates = [
            currentRate(inputs, now: now), lastNightRate(inputs, now: now, wake: wake, calendar: calendar)
        ].compactMap { $0 }
        guard let highest = rates.max() else { return nil }
        return highest * (1 + insulinMargin)
    }

    static func currentRate(_ inputs: BedtimeCheckInputs, now: Date) -> Double? {
        guard let basal = inputs.pump.basalDeliveryState,
            !basal.isStale(after: inputs.freshness.pumpStatusStaleAfter, now: now)
        else { return nil }
        switch basal.value {
        case .active(let rate), .tempRate(let rate, _): return rate.isFinite && rate >= 0 ? rate : nil
        case .suspended, .basalIQSuspended: return 0
        }
    }

    static func lastNightRate(_ inputs: BedtimeCheckInputs, now: Date, wake: Date, calendar: Calendar) -> Double? {
        let window = historyWindow(now: now, wake: wake, calendar: calendar)
        let span = window.upperBound.timeIntervalSince(window.lowerBound)
        guard span > 0 else { return nil }
        let delivered = DeliveredBasal(changes: inputs.deliveryChanges, from: window.lowerBound, to: window.upperBound)
        let covered = delivered.steps.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
        guard covered >= span * historyCoverage else { return nil }
        let basalUnits = delivered.steps.reduce(0) { $0 + $1.unitsPerHour * $1.end.timeIntervalSince($1.start) / 3600 }
        let bolusUnits = inputs.boluses.filter { window.contains($0.date) }.reduce(0) { $0 + max(0, $1.units) }
        // Basal over the hours the history covers; the boluses over the whole span (a gap may hide some, so
        // this errs low only where the record does).
        return basalUnits / (covered / 3600) + bolusUnits / (span / 3600)
    }
}

extension PumpCGMSession.Sensor {
    fileprivate var isUnknown: Bool { if case .unknown = self { true } else { false } }
}

extension Double {
    fileprivate var nonZeroPositive: Double? { isFinite && self > 0 ? self : nil }
}

// MARK: - The words

/// How the check's findings read, in the notification and on the settings screen.
public struct BedtimeWording: Sendable {
    public var calendar: Calendar
    /// The words that send the user to the pump.
    public var pump: PumpWording

    /// `calendar` carries the time zone and locale times are written in.
    public init(calendar: Calendar = .autoupdatingCurrent, pump: PumpWording = .ownScreen) {
        self.calendar = calendar
        self.pump = pump
    }

    /// A time, rounded down to the quarter hour: a prediction is never later than it says.
    func time(_ date: Date, rounded: Bool = true) -> String {
        var d = date
        if rounded {
            let c = calendar.dateComponents([.minute, .second, .nanosecond], from: date)
            let minute = c.minute ?? 0
            d = date.addingTimeInterval(
                -TimeInterval((minute % 15) * 60 + (c.second ?? 0)) - Double(c.nanosecond ?? 0) / 1e9)
        }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = calendar.locale ?? .autoupdatingCurrent
        return d.formatted(style)
    }

    func units(_ u: Double) -> String { "\(Int(u.rounded(.down))) U" }

    /// One line per issue.
    public func line(_ issue: BedtimeIssue) -> String {
        switch issue {
        case .notRead(let insulin, let battery, let cgm, let since):
            let parts = [insulin ? "insulin" : nil, battery ? "battery" : nil, cgm ? "CGM sensor" : nil]
            let what = "its " + Self.joined(parts.compactMap { $0 })
            let when = since.map { "since \(time($0, rounded: false))" } ?? "yet"
            return "faBolus hasn’t read the pump \(when), so it can’t check \(what). \(pump.bedtimeCheckOnPump)"
        case .cartridgeEmpty:
            return "The cartridge reads empty. Fill it before bed."
        case .insulinLow(let units, let lowLevel):
            return "About \(self.units(units)) left, at or below the pump’s low-insulin level of "
                + "\(self.units(lowLevel)). Fill the cartridge before bed."
        case .insulinWillGoLow(let units, let lowLevel, let at, let rate):
            return "About \(self.units(units)) left. At up to \(rateText(rate)) it could reach the pump’s "
                + "low-insulin level of \(self.units(lowLevel)) around \(time(at)). Fill the cartridge before bed."
        case .insulinWillRunOut(let units, let at, let rate):
            return "About \(self.units(units)) left. At up to \(rateText(rate)) it could run out around "
                + "\(time(at)). Fill the cartridge before bed."
        case .batteryLow(let percent, let alert):
            return "Pump battery at \(percent)%, near its low-power alert at \(alert)%. Charge it before bed."
        case .batteryWillGoLow(let percent, let byWake, let alert, let perHour, let measured):
            let rate = String(format: "%.1f%%/h", perHour)
            let how = measured ? "at up to the \(rate) it has been using" : "at up to \(rate)"
            return "Pump battery at \(percent)%; \(how) it could be near \(byWake)% by morning, below its "
                + "low-power alert at \(alert)%. Charge it before bed."
        case .sensorEnding(let title):
            return "The pump shows “\(title)”. Change the sensor before bed if you can, so it doesn’t end overnight."
        case .sensorEnds(let at, let known):
            return known
                ? "The CGM sensor’s session ends around \(time(at)). Change it before bed if you can."
                : "If your sensor is a 10-day one, its session ends around \(time(at)). Change it before bed "
                    + "if you can."
        case .transmitterBattery(let battery):
            let state = battery == .expired ? "expired" : "in error"
            return "The pump reports the CGM transmitter’s battery \(state). Replace the transmitter before bed "
                + "if you can."
        case .autoOff(let hours):
            return "The pump’s Auto-Off is set to \(hours) h: it alarms if no button is pressed for that long, "
                + "before morning. \(pump.bedtimeAutoOffAction)"
        }
    }

    func rateText(_ rate: Double) -> String { String(format: "%.1f U/h", rate) }

    /// The notification's title for a report with these issues.
    public func title(_ issues: [BedtimeIssue]) -> String {
        guard issues.count == 1, let issue = issues.first else { return "Before bed: \(issues.count) things" }
        switch issue {
        case .notRead: return "Bedtime check: pump not read"
        case .cartridgeEmpty, .insulinLow, .insulinWillGoLow, .insulinWillRunOut:
            return "Before bed: fill the cartridge"
        case .batteryLow, .batteryWillGoLow: return "Before bed: charge the pump"
        case .sensorEnding, .sensorEnds: return "Before bed: the CGM sensor"
        case .transmitterBattery: return "Before bed: the CGM transmitter"
        case .autoOff: return "Before bed: Auto-Off"
        }
    }

    /// "a", "a and b", "a, b and c".
    static func joined(_ parts: [String]) -> String {
        parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
    }

    public func body(_ issues: [BedtimeIssue]) -> String { issues.map(line).joined(separator: "\n") }

    // The watch's screen fits a few words a line: a full sentence alone fills it and the next item never
    // shows. So the watch gets a short line per item, what is wrong then what to do. One item's title
    // already says what to do, so its body gives only the facts.

    /// The body the watch shows: a short line per item, or the facts alone for one item.
    public func watchBody(_ issues: [BedtimeIssue]) -> String {
        guard issues.count == 1, let issue = issues.first else {
            return issues.map(watchLine).joined(separator: "\n")
        }
        return watchFacts(issue)
    }

    /// An item on the watch with others: what is wrong, then what to do.
    public func watchLine(_ issue: BedtimeIssue) -> String {
        switch issue {
        case .notRead(_, _, _, let since):
            return since.map { pump.bedtimeNotReadSince(time($0, rounded: false)) } ?? pump.bedtimeNotReadYet
        case .cartridgeEmpty: return "Cartridge empty: fill it"
        case .insulinLow(let units, _): return "Insulin ~\(self.units(units)), low: fill the cartridge"
        case .insulinWillGoLow(_, _, let at, _): return "Insulin low ~\(time(at)): fill the cartridge"
        case .insulinWillRunOut(_, let at, _): return "Insulin out ~\(time(at)): fill the cartridge"
        case .batteryLow(let percent, _): return "Battery \(percent)%: charge the pump"
        case .batteryWillGoLow(_, let byWake, _, _, _): return "Battery ~\(byWake)% by morning: charge the pump"
        case .sensorEnding: return "CGM sensor ending: change it"
        case .sensorEnds(let at, let known):
            return known ? "Sensor ends ~\(time(at)): change it" : "Sensor may end ~\(time(at)): change it"
        case .transmitterBattery(let battery):
            return "Transmitter battery \(battery == .expired ? "expired" : "error"): replace it"
        case .autoOff(let hours): return "Auto-Off \(hours) h: change it or press a button"
        }
    }

    /// An item alone on the watch, under a title that says what to do: the facts only.
    public func watchFacts(_ issue: BedtimeIssue) -> String {
        switch issue {
        case .notRead(_, _, _, let since):
            return since.map { "No pump reading since \(time($0, rounded: false))" } ?? "No pump reading yet"
        case .cartridgeEmpty: return "The cartridge reads empty"
        case .insulinLow(let units, let lowLevel):
            return "~\(self.units(units)) left, low level \(self.units(lowLevel))"
        case .insulinWillGoLow(let units, _, let at, _): return "~\(self.units(units)) left, low ~\(time(at))"
        case .insulinWillRunOut(let units, let at, _): return "~\(self.units(units)) left, out ~\(time(at))"
        case .batteryLow(let percent, let alert): return "Battery \(percent)%, alert at \(alert)%"
        case .batteryWillGoLow(let percent, let byWake, _, _, _): return "Battery \(percent)%, ~\(byWake)% by morning"
        case .sensorEnding(let title): return "The pump shows “\(title)”"
        case .sensorEnds(let at, let known):
            return known ? "Session ends ~\(time(at))" : "If a 10-day sensor, ends ~\(time(at))"
        case .transmitterBattery(let battery):
            return "Transmitter battery \(battery == .expired ? "expired" : "in error")"
        case .autoOff(let hours): return "Alarms after \(hours) h with no button pressed"
        }
    }

    public static let allClearTitle = "Bedtime check: all clear"
    public static let allClearBody = "Nothing on the pump or CGM looks likely to alert before morning."
    public static let couldNotCheckTitle = "Bedtime check didn’t run"
    /// The fallback on the watch: its title already says the check didn't run.
    public static let couldNotCheckWatchBody = PumpWording.ownScreen.bedtimeCouldNotCheckOnWatch

    /// What the fallback says when faBolus wasn't running at bedtime to check.
    public static func couldNotCheckBody(_ settings: BedtimeCheckSettings, pump: PumpWording = .ownScreen) -> String {
        var what: [String] = []
        if settings.checksInsulin { what.append("insulin") }
        if settings.checksBattery { what.append("battery") }
        if settings.checksCGM { what.append("CGM sensor") }
        let list = what.isEmpty ? "pump and CGM" : joined(what)
        return pump.bedtimeCouldNotCheck(list)
    }
}
