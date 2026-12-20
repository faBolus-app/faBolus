import Foundation
import faBolusCore

/// What the Siri and Shortcuts actions answer, worked out from the widgets' snapshot alone, so an action
/// answers the same whether or not the app is running. Each report judges its value at `now` on the same
/// window the phone uses for it, so a value past its window is never given as current: it is given marked
/// as stale with its age, and its "current" value is empty. Read-only: nothing here reaches the pump.
///
/// Each report has its sentence (`text`) and, when the app hasn't published for a while, a `note` saying
/// when it last did; `dialog` is both.
public enum StatusReports {
    /// The app hasn't published for long enough that it may not be running.
    static func publisherNote(_ snapshot: StatusSnapshot?, now: Date) -> String? {
        guard let snapshot, snapshot.isPublisherStale(asOf: now) else { return nil }
        return "faBolus last updated \(SpokenTime.ago(snapshot.publishedAt, now: now)). Open faBolus to refresh."
    }

    static func join(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The answer when the app has never published a snapshot.
    public static let noSnapshot = "faBolus hasn't saved any status yet. Open faBolus first."

    /// The answer when the snapshot is from before the app published what an action needs.
    static let noDetails = "faBolus hasn't saved this yet. Open faBolus first."

    /// The saved snapshot names no pump, so this uses the words for a pump with its own screen, the only
    /// kind this build connects to.
    static let outcomeUnconfirmed =
        "A bolus's outcome isn't confirmed yet. \(PumpWording.ownScreen.checkBeforeDosingAgain)"
}

/// A report's sentence and its note.
public protocol SpokenReport {
    var text: String { get }
    var note: String? { get }
}

extension SpokenReport {
    public var dialog: String { StatusReports.join([text, note]) }
}

/// Ages read aloud: "just now", "3 minutes ago", "2 hours 5 minutes ago", "3 days ago".
public enum SpokenTime {
    public static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if minutes < 1 { return "just now" }
        return "\(span(minutes: minutes)) ago"
    }

    public static func span(minutes: Int) -> String {
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        if minutes < 60 { return plural(minutes, "minute") }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? plural(hours, "hour") : "\(plural(hours, "hour")) \(plural(rest, "minute"))"
        }
        return plural(hours / 24, "day")
    }

    /// Whole minutes since the value's time, or `nil` when its age can't be known.
    static func minutes<V>(_ o: Observed<V>, now: Date) -> Int? { o.age(now: now).map { Int($0 / 60) } }

    /// "3 minutes ago", from the same age the freshness check uses, or the words for a time that can't be
    /// trusted.
    static func when<V>(_ o: Observed<V>, now: Date) -> String {
        guard let age = o.age(now: now) else { return "at a time that can't be known" }
        return ago(now.addingTimeInterval(-age), now: now)
    }
}

// MARK: - Glucose

/// The glucose the phone shows, as the dashboard judges it: current, stale (marked, with its age), hidden
/// (past the hide window, given without its number), or none. Staleness is from the measurement time.
public struct GlucoseReport: SpokenReport, Sendable, Hashable {
    public enum State: String, Sendable, Hashable { case current, stale, hidden, none }

    public var state: State
    /// The reading while it is current; `nil` otherwise, so a shortcut can't take a stale value as current.
    public var currentMgdl: Int?
    /// The newest reading, current or stale; `nil` when hidden or there is none.
    public var lastMgdl: Int?
    /// The trend the source reported, only while the reading is current.
    public var trend: GlucoseTrend?
    /// The sensor read LOW or HIGH: the number is only the edge of its range.
    public var outOfRange: GlucoseOutOfRange?
    public var measuredAt: Date?
    /// Whole minutes since the measurement; `nil` when its age can't be known.
    public var ageMinutes: Int?
    /// The backup source's name while it supplies the reading; `nil` for the pump's CGM.
    public var sourceName: String?
    /// The reading came from the backup source, named or not.
    public var fromBackup = false
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, now: Date) {
        state = .none
        text = StatusReports.noSnapshot
        note = StatusReports.publisherNote(snapshot, now: now)
        guard let snapshot, let glucose = snapshot.glucose else {
            if snapshot != nil { text = "No glucose reading yet." }
            return
        }
        measuredAt = glucose.measuredAt
        ageMinutes = SpokenTime.minutes(glucose, now: now)
        sourceName = snapshot.glucoseSourceName
        fromBackup = glucose.source != .pump
        let from = sourceName.map { " from \($0)" } ?? (fromBackup ? " from the backup CGM" : "")
        switch snapshot.glucosePresentation(asOf: now) {
        case .none:
            text = "No glucose reading yet."
        case .current(let g):
            state = .current
            currentMgdl = g.mgdl
            lastMgdl = g.mgdl
            trend = g.trend
            outOfRange = g.outOfRange
            let trendWords = g.trend.map { ", \(Self.words($0))" } ?? ""
            text = "\(Self.value(g, unit: snapshot.unit))\(trendWords), \(SpokenTime.when(glucose, now: now))\(from)."
        case .stale(let g, _):
            state = .stale
            lastMgdl = g.mgdl
            outOfRange = g.outOfRange
            text =
                "No current glucose. The last reading, \(Self.value(g, unit: snapshot.unit)), is stale: it was "
                + "taken \(SpokenTime.when(glucose, now: now))\(from)."
        case .hidden:
            state = .hidden
            text = "No current glucose. The last reading was \(SpokenTime.when(glucose, now: now))."
        }
    }

    /// "124 mg/dL", or the sensor's LOW or HIGH, whose number is only the edge of its range.
    static func value(_ g: PumpGlucose, unit: GlucoseUnit) -> String {
        switch g.outOfRange {
        case .low: return "LOW, below the range the sensor can measure"
        case .high: return "HIGH, above the range the sensor can measure"
        case nil: return "\(unit.format(mgdl: g.mgdl)) mg/dL"
        }
    }

    /// The trend in words, one for each of the seven arrows.
    public static func words(_ trend: GlucoseTrend) -> String {
        switch trend {
        case .flat: return "steady"
        case .rising: return "rising slowly"
        case .up: return "rising"
        case .upUp: return "rising quickly"
        case .falling: return "falling slowly"
        case .down: return "falling"
        case .downDown: return "falling quickly"
        }
    }
}

// MARK: - Pump values

/// One pump value judged on its window: current, stale (read once, past its window) or never read.
public struct PumpValueReport<Value: Sendable & Hashable>: SpokenReport, Sendable, Hashable {
    public enum State: String, Sendable, Hashable { case current, stale, none }

    public var state: State
    /// The value while it is current; `nil` otherwise.
    public var current: Value?
    /// The value last read, current or not.
    public var last: Value?
    public var readAt: Date?
    public var ageMinutes: Int?
    public var text: String
    public var note: String?

    /// - Parameters:
    ///   - currentText: the sentence for a current value.
    ///   - staleText: the sentence for a stale one, given when it was read ("12 minutes ago").
    init(
        _ observed: Observed<Value>?, window: TimeInterval, snapshot: StatusSnapshot?, now: Date, none: String,
        currentText: (Value) -> String, staleText: (Value, String) -> String
    ) {
        state = .none
        note = StatusReports.publisherNote(snapshot, now: now)
        guard snapshot != nil else {
            text = StatusReports.noSnapshot
            return
        }
        guard let observed else {
            text = none
            return
        }
        last = observed.value
        readAt = observed.measuredAt
        ageMinutes = SpokenTime.minutes(observed, now: now)
        if let value = observed.valueIfFresh(within: window, now: now) {
            state = .current
            current = value
            text = currentText(value)
        } else {
            state = .stale
            text = staleText(observed.value, SpokenTime.when(observed, now: now))
        }
    }
}

extension StatusReports {
    /// Active insulin, on the window the dose path uses.
    public static func insulinOnBoard(_ snapshot: StatusSnapshot?, now: Date) -> PumpValueReport<Double> {
        PumpValueReport(
            snapshot?.insulinOnBoard, window: snapshot?.freshness.insulinOnBoardStaleAfter ?? 0, snapshot: snapshot,
            now: now, none: "Active insulin hasn't been read from the pump.",
            currentText: { "\(formatUnits($0)) of active insulin." },
            staleText: { "Active insulin isn't current. It was \(formatUnits($0)) when read \($1)." })
    }

    /// The insulin left in the cartridge as the dashboard shows it (`CartridgeShown`): with the "+" the pump's
    /// home screen shows before it, none when the gauge says empty, and low or empty said.
    public static func insulinRemaining(_ snapshot: StatusSnapshot?, now: Date) -> PumpValueReport<Double> {
        let window = snapshot?.freshness.pumpStatusStaleAfter ?? 0
        let shown = snapshot?.cartridge(asOf: now)
        let empty = shown?.isEmpty == true
        let plus = shown?.plus == true && !empty
        let low = shown?.isLow == true ? (empty ? " The cartridge is empty." : " The cartridge is low.") : ""
        // The level as read: 0 when the gauge read with it said empty, current or not.
        let level = snapshot.flatMap { s in
            s.reservoirUnits.map { o in
                o.map { _ in
                    CartridgeShown.levelAsRead(
                        o, gauge: s.cartridgeGauge, lowFrom: s.cartridgeGauge != nil ? .gauge : .threshold)
                }
            }
        }
        return PumpValueReport(
            level, window: window, snapshot: snapshot,
            now: now, none: "The cartridge hasn't been read from the pump.",
            currentText: {
                "\(plus ? "+" : "")\(String(format: "%.0f", $0)) units of insulin left in the cartridge.\(low)"
            },
            staleText: {
                "The cartridge reading isn't current. It was \(String(format: "%.0f", $0)) units when read \($1)."
            })
    }

    public static func battery(_ snapshot: StatusSnapshot?, now: Date) -> PumpValueReport<PumpBattery> {
        PumpValueReport(
            snapshot?.battery, window: snapshot?.freshness.pumpStatusStaleAfter ?? 0, snapshot: snapshot, now: now,
            none: "The pump's battery hasn't been read.",
            currentText: { "Pump battery \($0.percent)%\($0.isCharging == true ? ", charging" : "")." },
            staleText: { "The pump's battery reading isn't current. It was \($0.percent)% when read \($1)." })
    }

    public static func basal(_ snapshot: StatusSnapshot?, now: Date) -> PumpValueReport<BasalDeliveryState> {
        PumpValueReport(
            snapshot?.basal, window: snapshot?.freshness.pumpStatusStaleAfter ?? 0, snapshot: snapshot, now: now,
            none: "Basal delivery hasn't been read from the pump.",
            currentText: { basalText($0) },
            staleText: { "Basal delivery isn't current. When read \($1): \(basalText($0))" })
    }

    static func basalText(_ basal: BasalDeliveryState) -> String {
        switch basal {
        case .active(let rate): return "Basal \(String(format: "%.2f", rate)) units per hour."
        case .tempRate(let rate, let percent):
            return "Temp rate\(percent.map { " \($0)%" } ?? ""): \(String(format: "%.2f", rate)) units per hour."
        case .suspended: return "Insulin delivery is suspended."
        case .basalIQSuspended: return "Basal-IQ has stopped basal for a predicted low."
        }
    }

    public static func controlIQ(_ snapshot: StatusSnapshot?, now: Date) -> PumpValueReport<ControlIQStatus> {
        PumpValueReport(
            snapshot?.controlIQ, window: snapshot?.freshness.settingsStatusStaleAfter ?? 0, snapshot: snapshot,
            now: now,
            none: "Control-IQ hasn't been read from the pump.",
            currentText: { controlIQText($0) },
            staleText: { "Control-IQ's state isn't current. When read \($1): \(controlIQText($0))" })
    }

    static func controlIQText(_ c: ControlIQStatus) -> String {
        guard c.isEnabled else { return "Control-IQ is off." }
        switch c.activity {
        case .normal: return "Control-IQ is on."
        case .sleep: return "Control-IQ is on, in Sleep."
        case .exercise: return "Control-IQ is on, in Exercise."
        }
    }
}

// MARK: - Last bolus

/// The last bolus the pump reported. It is history, so it is given whatever its age, with its time.
public struct LastBolusReport: SpokenReport, Sendable, Hashable {
    /// The units the pump says went in, or the units asked for until it says.
    public var units: Double?
    /// The units asked for, when the pump's status said; the pump's history gives only what went in.
    public var programmedUnits: Double?
    public var deliveredUnits: Double?
    /// When it started (the pump's status) or when the pump recorded it (its history).
    public var at: Date?
    public var minutesAgo: Int?
    /// The dose of a bolus the pump was delivering when last read, if read recently enough to say so.
    public var runningUnits: Double?
    /// A bolus's outcome isn't confirmed: check the pump.
    public var outcomeUnconfirmed = false
    /// The pump isn't connected now, so a bolus given since it was last read may be missing.
    public var pumpUnreachable = false
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, now: Date) {
        note = StatusReports.publisherNote(snapshot, now: now)
        guard let snapshot else {
            text = StatusReports.noSnapshot
            return
        }
        var parts: [String] = []
        runningUnits = snapshot.runningBolus(asOf: now)?.units
        if let running = runningUnits { parts.append("A \(formatUnits(running)) bolus is being delivered.") }
        // The newer of the pump's status and its history (`LastBolus`).
        let history = snapshot.details?.historyBolus
        if let last = LastBolus.newest(status: snapshot.details?.lastBolus?.value, history: history) {
            units = last.units
            programmedUnits = last.programmedUnits
            deliveredUnits = last.deliveredUnits
            at = last.at
        } else if let last = snapshot.lastBolus {
            // A snapshot from before the details: its time is the bolus's start.
            units = last.value
            at = last.measuredAt
        }
        if let units, let at {
            minutesAgo = Int(max(0, now.timeIntervalSince(at)) / 60)
            var amount = formatUnits(units)
            if let delivered = deliveredUnits, let programmed = programmedUnits, abs(delivered - programmed) >= 0.005 {
                amount = "\(formatUnits(delivered)) of \(formatUnits(programmed))"
            }
            parts.append("Last bolus: \(amount), \(SpokenTime.ago(at, now: now)).")
        } else if runningUnits == nil {
            // The history the phone holds is the chart's day: an older bolus isn't "none".
            parts.append(
                snapshot.details == nil ? "No bolus has been read from the pump." : "No bolus in the last day.")
        }
        // While connected the pump tells the phone of a new bolus; while not, one given on the pump since it
        // was last read isn't known, so the answer says so rather than offering the old one as the last.
        pumpUnreachable = !snapshot.isConnected(asOf: now)
        if pumpUnreachable, units != nil {
            parts.append("The pump isn't connected, so a bolus given since it was last read may be missing.")
        }
        outcomeUnconfirmed = snapshot.details?.bolusOutcomeUnconfirmed ?? false
        if outcomeUnconfirmed { parts.append(StatusReports.outcomeUnconfirmed) }
        text = StatusReports.join(parts)
    }
}

// MARK: - Alerts

public struct AlertsReport: SpokenReport, Sendable, Hashable {
    public var alerts: [StatusSnapshot.Alert] = []
    /// The snapshot carries the alert list (`false` before the app first published it).
    public var known = false
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, now: Date) {
        note = StatusReports.publisherNote(snapshot, now: now)
        guard let snapshot else {
            text = StatusReports.noSnapshot
            return
        }
        guard let details = snapshot.details else {
            text = StatusReports.noDetails
            return
        }
        alerts = details.alerts
        known = true
        switch alerts.count {
        case 0: text = "No alerts."
        case 1: text = "1 alert: \(alerts[0].title)."
        default: text = "\(alerts.count) alerts: \(alerts.map(\.title).joined(separator: "; "))."
        }
    }
}

// MARK: - Connection and CGM

public struct ConnectionReport: SpokenReport, Sendable, Hashable {
    /// The link was up at the last publish and the app is still publishing.
    public var connected = false
    public var link: PumpLinkState?
    public var paired: Bool?
    public var publishedAt: Date?
    /// The backup source's name while it supplies the glucose; `nil` for the pump's CGM.
    public var glucoseSourceName: String?
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, now: Date) {
        note = StatusReports.publisherNote(snapshot, now: now)
        guard let snapshot else {
            text = StatusReports.noSnapshot
            return
        }
        connected = snapshot.isConnected(asOf: now)
        link = snapshot.details?.link
        paired = snapshot.details?.paired
        publishedAt = snapshot.publishedAt
        glucoseSourceName = snapshot.glucoseSourceName
        let pump: String
        if snapshot.isPublisherStale(asOf: now) {
            pump = "The pump's connection isn't known."
        } else if paired == false {
            pump = "No pump is paired."
        } else if connected {
            pump = "The pump is connected."
        } else {
            switch link {
            case .scanning: pump = "The pump isn't connected. faBolus is looking for it."
            case .connecting, .authenticating: pump = "The pump isn't connected yet. faBolus is connecting."
            case .connected, .disconnected, nil: pump = "The pump isn't connected."
            }
        }
        text = StatusReports.join([pump, glucoseSourceName.map { "Glucose is coming from \($0)." }])
    }
}

/// The pump's CGM, from its home screen and its sensor session, on the pump-status window.
public struct CGMReport: SpokenReport, Sendable, Hashable {
    /// The pump's CGM state in words, while current.
    public var state: String?
    public var sessionActive: Bool?
    public var sensorStarted: Date?
    public var lastCalibration: Date?
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, now: Date) {
        note = StatusReports.publisherNote(snapshot, now: now)
        guard let snapshot else {
            text = StatusReports.noSnapshot
            return
        }
        guard let details = snapshot.details else {
            text = StatusReports.noDetails
            return
        }
        let window = snapshot.freshness.pumpStatusStaleAfter
        var parts: [String] = []
        if let display = details.cgmDisplay?.valueIfFresh(within: window, now: now) {
            let words = Self.stateText(display.state)
            state = words
            parts.append("The pump's CGM shows \(words).")
            if display.checkBG { parts.append("Check BG: the reading may not be accurate.") }
        }
        // The session comes with the 10-minute settings reads, so it's judged on their window.
        let sessionWindow = snapshot.freshness.settingsStatusStaleAfter
        sessionActive = details.cgmSessionActive?.valueIfFresh(within: sessionWindow, now: now)
        switch sessionActive {
        case true?:
            if let times = details.cgmSessionTimes?.valueIfFresh(within: sessionWindow, now: now) {
                sensorStarted = times.sensorStarted
                lastCalibration = times.lastCalibration
            }
            parts.append(
                sensorStarted.map { "The sensor started \(SpokenTime.ago($0, now: now))." }
                    ?? "A sensor session is running.")
            if let lastCalibration { parts.append("Last calibrated \(SpokenTime.ago(lastCalibration, now: now)).") }
        case false?:
            parts.append("No sensor session is running on the pump.")
        case nil:
            if state == nil { parts.append("The pump's CGM hasn't been read recently.") }
        }
        if let name = snapshot.glucoseSourceName { parts.append("Glucose is coming from \(name).") }
        text = StatusReports.join(parts)
    }

    static func stateText(_ state: PumpCGMState) -> String {
        switch state {
        case .noError: return "a reading"
        case .warmingUp: return "the sensor warming up"
        case .calibrate: return "Calibrate CGM"
        case .calibrationError: return "a calibration error"
        case .replaceSensor: return "Replace Sensor"
        case .sensorFailed: return "Sensor Failed"
        case .replaceTransmitter: return "Replace Transmitter"
        case .restartSensor: return "Restart Sensor"
        case .outOfRange: return "the CGM out of range of the pump"
        case .noReading: return "no reading"
        case .low: return "LOW"
        case .high: return "HIGH"
        case .unknown(let id): return "a CGM state faBolus doesn't know (\(id))"
        }
    }
}

// MARK: - History

/// The last 1 to 24 hours of the day of glucose the snapshot carries: what the readings and the
/// time-in-range actions both work from.
public struct GlucoseWindow: Sendable, Hashable {
    public static let maxHours = 24

    /// The window asked for, clamped to the day the app keeps.
    public var hours: Int
    /// The readings in the window, oldest first.
    public var readings: [StatusSnapshot.Point] = []
    /// The snapshot carries the day of glucose (`false` before the app first published it).
    public var known = false

    public init(_ snapshot: StatusSnapshot?, hours: Int, now: Date) {
        self.hours = min(max(hours, 1), Self.maxHours)
        guard let day = snapshot?.details?.day else { return }
        known = true
        let start = now.addingTimeInterval(-Double(self.hours) * 3600)
        readings = day.filter { $0.t >= start && $0.t <= now }
    }

    /// "the last hour", "the last 3 hours".
    var phrase: String { hours == 1 ? "the last hour" : "the last \(hours) hours" }

    /// What's said when there's nothing to work from: no snapshot, or none with the day of glucose.
    static func unavailable(_ snapshot: StatusSnapshot?) -> String {
        snapshot == nil ? StatusReports.noSnapshot : StatusReports.noDetails
    }
}

/// The glucose readings of a window, for a shortcut to log or chart.
public struct GlucoseReadingsReport: SpokenReport, Sendable, Hashable {
    public var window: GlucoseWindow
    public var readings: [StatusSnapshot.Point] { window.readings }
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, hours: Int, now: Date) {
        window = GlucoseWindow(snapshot, hours: hours, now: now)
        note = StatusReports.publisherNote(snapshot, now: now)
        guard window.known else {
            text = GlucoseWindow.unavailable(snapshot)
            return
        }
        let n = window.readings.count
        text = "\(n) glucose reading\(n == 1 ? "" : "s") in \(window.phrase)."
    }
}

/// Glucose statistics over a window, worked out as the app's statistics card does (70–180 mg/dL in range,
/// each reading counted once).
public struct GlucoseStatisticsReport: SpokenReport, Sendable, Equatable {
    public var window: GlucoseWindow
    public var hours: Int { window.hours }
    public var readings: [StatusSnapshot.Point] { window.readings }
    public var statistics: GlucoseStatistics = .empty
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, hours: Int, now: Date) {
        window = GlucoseWindow(snapshot, hours: hours, now: now)
        note = StatusReports.publisherNote(snapshot, now: now)
        guard window.known else {
            text = GlucoseWindow.unavailable(snapshot)
            return
        }
        statistics = GlucoseStatistics(readings: window.readings.map { GlucoseReading(date: $0.t, mgdl: $0.mgdl) })
        guard statistics.count > 0 else {
            text = "No glucose readings in \(window.phrase)."
            return
        }
        func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }
        let s = statistics
        text = StatusReports.join([
            "Time in range, \(GlucoseThresholds.low) to \(GlucoseThresholds.high) mg/dL, over \(window.phrase): "
                + "\(pct(s.timeInRangePct)).",
            "Below range \(pct(s.veryLowPct + s.lowPct)), above range \(pct(s.highPct + s.veryHighPct)).",
            "Average \(Int(s.mean.rounded())) mg/dL, from \(s.count) reading\(s.count == 1 ? "" : "s")."
        ])
    }
}

// MARK: - Everything

/// Every report at once, for a shortcut that wants the whole picture, with a short spoken summary: the
/// glucose, the active insulin while current, and anything that needs attention.
public struct StatusSummaryReport: SpokenReport, Sendable, Hashable {
    public var glucose: GlucoseReport
    public var insulinOnBoard: PumpValueReport<Double>
    public var insulinRemaining: PumpValueReport<Double>
    public var battery: PumpValueReport<PumpBattery>
    public var basal: PumpValueReport<BasalDeliveryState>
    public var controlIQ: PumpValueReport<ControlIQStatus>
    public var lastBolus: LastBolusReport
    public var alerts: AlertsReport
    public var connection: ConnectionReport
    public var publishedAt: Date?
    public var text: String
    public var note: String?

    public init(_ snapshot: StatusSnapshot?, now: Date) {
        glucose = GlucoseReport(snapshot, now: now)
        insulinOnBoard = StatusReports.insulinOnBoard(snapshot, now: now)
        insulinRemaining = StatusReports.insulinRemaining(snapshot, now: now)
        battery = StatusReports.battery(snapshot, now: now)
        basal = StatusReports.basal(snapshot, now: now)
        controlIQ = StatusReports.controlIQ(snapshot, now: now)
        lastBolus = LastBolusReport(snapshot, now: now)
        alerts = AlertsReport(snapshot, now: now)
        connection = ConnectionReport(snapshot, now: now)
        publishedAt = snapshot?.publishedAt
        note = StatusReports.publisherNote(snapshot, now: now)
        guard let snapshot else {
            text = StatusReports.noSnapshot
            return
        }
        var parts = [glucose.text]
        if insulinOnBoard.state == .current { parts.append(insulinOnBoard.text) }
        if let basal = basal.current, basal == .suspended || basal == .basalIQSuspended {
            parts.append(StatusReports.basalText(basal))
        }
        if alerts.known, !alerts.alerts.isEmpty { parts.append(alerts.text) }
        if lastBolus.outcomeUnconfirmed { parts.append(StatusReports.outcomeUnconfirmed) }
        // A stale publisher's link is already covered by the note.
        if !snapshot.isPublisherStale(asOf: now), !connection.connected { parts.append(connection.text) }
        text = StatusReports.join(parts)
    }
}

// MARK: - Waiting for the pump's first reads

/// Right after faBolus starts (iOS starting it to answer Siri, say), the snapshot is the last process's.
/// An action waits a few seconds, no more, for the reads the pump connection makes anyway, by re-reading
/// the snapshot the app saves; it asks the pump for nothing.
public enum FreshSnapshot {
    /// The most an action waits.
    public static let limit: TimeInterval = 8
    public static let poll: TimeInterval = 0.25

    /// The snapshot once `ready` holds for it, or once `pending` stops (the launch's first moments are
    /// over, or no pump is paired), or at the limit: then whatever the snapshot holds, judged as always.
    @MainActor
    public static func load(
        _ load: () -> StatusSnapshot?, ready: (StatusSnapshot) -> Bool, pending: () -> Bool,
        sleep: (TimeInterval) async -> Void, limit: TimeInterval = limit, poll: TimeInterval = poll
    ) async -> StatusSnapshot? {
        var snapshot = load()
        var waited: TimeInterval = 0
        while waited < limit, pending(), snapshot.map(ready) != true {
            await sleep(poll)
            waited += poll
            snapshot = load()
        }
        return snapshot
    }

    /// The connection's first reads are in: connected, with active insulin current, which the pump reports
    /// first whether or not it has a CGM reading.
    public static func firstReadsArrived(_ s: StatusSnapshot, now: Date) -> Bool {
        s.isConnected(asOf: now) && s.insulinOnBoardIfFresh(asOf: now) != nil
    }

    /// The glucose is current, or the pump has been read and has none current to give.
    public static func glucoseReady(_ s: StatusSnapshot, now: Date) -> Bool {
        if case .current = s.glucosePresentation(asOf: now) { return true }
        return firstReadsArrived(s, now: now)
    }
}
