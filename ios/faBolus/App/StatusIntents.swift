import AppIntents
import Foundation
import StatusContent
import faBolusCore

// Siri and Shortcuts actions that read what faBolus knows. Every one is read-only: it reads the widgets'
// snapshot in the App Group and nothing else, so it answers the same whether or not the app is running, and
// none can reach the pump, the bolus path, the settings or the stored history. The answers and their rules
// (a stale value is given marked as stale with its age, never as current) are `StatusContent`'s
// `StatusReports`; these only hand them to iOS.

/// Where the actions read. Tests set their own.
@MainActor
enum StatusSource {
    static var load: () -> StatusSnapshot? = { StatusSnapshotStore().load() }
    static var now: () -> Date = { Date() }
    /// faBolus has just started and hasn't read the pump yet (`AppModel.isAwaitingFirstPumpRead`).
    static var pumpReadPending: () -> Bool = { IntentHost.model?.isAwaitingFirstPumpRead ?? false }
    static var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    /// The snapshot, after waiting a few seconds for the pump's first reads when faBolus has just started
    /// and `ready` doesn't yet hold (`FreshSnapshot`). Waiting re-reads the saved snapshot; it asks the pump
    /// for nothing.
    static func snapshot(readyWhen ready: (StatusSnapshot, Date) -> Bool) async -> StatusSnapshot? {
        await FreshSnapshot.load(load, ready: { ready($0, now()) }, pending: pumpReadPending, sleep: sleep)
    }
}

// MARK: - Enums

enum GlucoseStateAppEnum: String, AppEnum {
    case current, stale, tooOld, noReading

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Glucose State" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .current: "Current", .stale: "Stale", .tooOld: "Too old to show", .noReading: "No reading"
        ]
    }

    init(_ state: GlucoseReport.State) {
        switch state {
        case .current: self = .current
        case .stale: self = .stale
        case .hidden: self = .tooOld
        case .none: self = .noReading
        }
    }
}

enum GlucoseTrendAppEnum: String, AppEnum {
    case risingQuickly, rising, risingSlowly, steady, fallingSlowly, falling, fallingQuickly

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Glucose Trend" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .risingQuickly: "Rising quickly", .rising: "Rising", .risingSlowly: "Rising slowly", .steady: "Steady",
            .fallingSlowly: "Falling slowly", .falling: "Falling", .fallingQuickly: "Falling quickly"
        ]
    }

    init(_ trend: GlucoseTrend) {
        switch trend {
        case .upUp: self = .risingQuickly
        case .up: self = .rising
        case .rising: self = .risingSlowly
        case .flat: self = .steady
        case .falling: self = .fallingSlowly
        case .down: self = .falling
        case .downDown: self = .fallingQuickly
        }
    }
}

enum ControlIQAppEnum: String, AppEnum {
    case off, on, sleep, exercise

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Control-IQ State" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.off: "Off", .on: "On", .sleep: "Sleep", .exercise: "Exercise"]
    }

    init(_ status: ControlIQStatus) {
        guard status.isEnabled else {
            self = .off
            return
        }
        switch status.activity {
        case .normal: self = .on
        case .sleep: self = .sleep
        case .exercise: self = .exercise
        }
    }
}

enum BasalStateAppEnum: String, AppEnum {
    case delivering, tempRate, suspended, basalIQStopped

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Basal State" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .delivering: "Delivering", .tempRate: "Temp rate", .suspended: "Suspended",
            .basalIQStopped: "Stopped by Basal-IQ"
        ]
    }

    init(_ basal: BasalDeliveryState) {
        switch basal {
        case .active: self = .delivering
        case .tempRate: self = .tempRate
        case .suspended: self = .suspended
        case .basalIQSuspended: self = .basalIQStopped
        }
    }

    /// The rate the pump reports delivering; `nil` while suspended.
    static func rate(_ basal: BasalDeliveryState) -> Double? {
        switch basal {
        case .active(let rate), .tempRate(let rate, _): return rate
        case .suspended, .basalIQSuspended: return nil
        }
    }
}

enum AlertSeverityAppEnum: String, AppEnum {
    case critical, warning, info

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Alert Severity" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.critical: "Critical", .warning: "Warning", .info: "Information"]
    }

    init(_ severity: AlertSeverity) {
        switch severity {
        case .critical: self = .critical
        case .warning: self = .warning
        case .info: self = .info
        }
    }
}

// MARK: - Entities

struct GlucoseReadingEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Glucose Reading" }

    /// Empty unless the reading is current, so a shortcut can't use a stale value as current. A LOW or HIGH
    /// reading gives the sensor's limit, so a check like "below 70" still holds; Beyond Sensor Range says so.
    @Property(title: "Current Glucose (mg/dL)") var currentMgdl: Int?
    @Property(title: "Last Reading (mg/dL)") var lastMgdl: Int?
    @Property(title: "Is Current") var isCurrent: Bool?
    @Property(title: "State") var state: GlucoseStateAppEnum?
    /// Only while the reading is current.
    @Property(title: "Trend") var trend: GlucoseTrendAppEnum?
    /// LOW or HIGH: the sensor is beyond its range and the number is only its edge.
    @Property(title: "Beyond Sensor Range") var beyondRange: String?
    @Property(title: "Measured At") var measuredAt: Date?
    @Property(title: "Age (minutes)") var ageMinutes: Int?
    @Property(title: "Source") var source: String?
    @Property(title: "Summary") var summary: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(summary ?? "")") }

    init() {}

    init(_ r: GlucoseReport) {
        currentMgdl = r.currentMgdl
        lastMgdl = r.lastMgdl
        isCurrent = r.state == .current
        state = GlucoseStateAppEnum(r.state)
        trend = r.trend.map(GlucoseTrendAppEnum.init)
        beyondRange = r.outOfRange.map { $0 == .low ? "LOW" : "HIGH" }
        measuredAt = r.measuredAt
        ageMinutes = r.ageMinutes
        source = r.state == .none ? nil : r.fromBackup ? (r.sourceName ?? "Backup CGM") : "Pump CGM"
        summary = r.dialog
    }
}

struct GlucosePointEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Glucose Reading Point" }

    @Property(title: "Glucose (mg/dL)") var mgdl: Int?
    @Property(title: "Measured At") var date: Date?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(mgdl.map { "\($0) mg/dL" } ?? "")",
            subtitle: "\(date?.formatted(date: .omitted, time: .shortened) ?? "")")
    }

    init() {}

    init(_ p: StatusSnapshot.Point) {
        mgdl = p.mgdl
        date = p.t
    }
}

struct LastBolusEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Last Bolus" }

    @Property(title: "Units") var units: Double?
    @Property(title: "Units Asked For") var programmedUnits: Double?
    @Property(title: "Units Delivered") var deliveredUnits: Double?
    @Property(title: "Time") var at: Date?
    @Property(title: "Minutes Ago") var minutesAgo: Int?
    @Property(title: "Bolus Being Delivered (units)") var runningUnits: Double?
    @Property(title: "Outcome Unconfirmed") var outcomeUnconfirmed: Bool?
    /// A bolus given on the pump since it was last read may be missing.
    @Property(title: "Pump Not Connected") var pumpUnreachable: Bool?
    @Property(title: "Summary") var summary: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(summary ?? "")") }

    init() {}

    init(_ r: LastBolusReport) {
        units = r.units
        programmedUnits = r.programmedUnits
        deliveredUnits = r.deliveredUnits
        at = r.at
        minutesAgo = r.minutesAgo
        runningUnits = r.runningUnits
        outcomeUnconfirmed = r.outcomeUnconfirmed
        pumpUnreachable = r.pumpUnreachable
        summary = r.dialog
    }
}

struct PhoneAlertEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "faBolus Alert" }

    @Property(title: "Title") var title: String?
    @Property(title: "Message") var message: String?
    @Property(title: "Severity") var severity: AlertSeverityAppEnum?
    @Property(title: "From the Pump") var fromPump: Bool?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title ?? "")", subtitle: "\(message ?? "")")
    }

    init() {}

    init(_ a: StatusSnapshot.Alert) {
        title = a.title
        message = a.body
        severity = AlertSeverityAppEnum(a.severity)
        fromPump = a.fromPump
    }
}

struct GlucoseStatisticsEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Glucose Statistics" }

    @Property(title: "Hours") var hours: Int?
    @Property(title: "Readings") var readings: Int?
    @Property(title: "Time in Range (%)") var timeInRange: Double?
    @Property(title: "Below Range (%)") var belowRange: Double?
    @Property(title: "Very Low, Under 54 (%)") var veryLow: Double?
    @Property(title: "Low, 54 to 69 (%)") var low: Double?
    @Property(title: "Above Range (%)") var aboveRange: Double?
    @Property(title: "High, 181 to 250 (%)") var high: Double?
    @Property(title: "Very High, Over 250 (%)") var veryHigh: Double?
    @Property(title: "Average (mg/dL)") var mean: Double?
    @Property(title: "GMI (%)") var gmi: Double?
    @Property(title: "Coefficient of Variation (%)") var cv: Double?
    @Property(title: "Summary") var summary: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(summary ?? "")") }

    init() {}

    /// With no readings every statistic is empty, never zero.
    init(_ r: GlucoseStatisticsReport) {
        hours = r.hours
        readings = r.statistics.count
        summary = r.dialog
        guard r.statistics.count > 0 else { return }
        let s = r.statistics
        timeInRange = s.timeInRangePct
        belowRange = s.veryLowPct + s.lowPct
        veryLow = s.veryLowPct
        low = s.lowPct
        aboveRange = s.highPct + s.veryHighPct
        high = s.highPct
        veryHigh = s.veryHighPct
        mean = s.mean
        gmi = s.gmi
        cv = s.cv
    }
}

struct CGMStatusEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "CGM Status" }

    @Property(title: "Pump's CGM State") var state: String?
    @Property(title: "Sensor Session Running") var sessionActive: Bool?
    @Property(title: "Sensor Started") var sensorStarted: Date?
    @Property(title: "Last Calibration") var lastCalibration: Date?
    @Property(title: "Summary") var summary: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(summary ?? "")") }

    init() {}

    init(_ r: CGMReport) {
        state = r.state
        sessionActive = r.sessionActive
        sensorStarted = r.sensorStarted
        lastCalibration = r.lastCalibration
        summary = r.dialog
    }
}

/// Everything at once. Each value is empty unless current on its own window.
struct PumpStatusEntity: TransientAppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "faBolus Status" }

    @Property(title: "Summary") var summary: String?
    @Property(title: "Current Glucose (mg/dL)") var currentGlucose: Int?
    @Property(title: "Last Glucose Reading (mg/dL)") var lastGlucose: Int?
    @Property(title: "Glucose State") var glucoseState: GlucoseStateAppEnum?
    @Property(title: "Glucose Trend") var glucoseTrend: GlucoseTrendAppEnum?
    @Property(title: "Glucose Measured At") var glucoseMeasuredAt: Date?
    @Property(title: "Active Insulin (units)") var insulinOnBoard: Double?
    @Property(title: "Insulin Remaining (units)") var insulinRemaining: Double?
    @Property(title: "Pump Battery (%)") var batteryPercent: Int?
    @Property(title: "Pump Charging") var charging: Bool?
    @Property(title: "Basal State") var basalState: BasalStateAppEnum?
    @Property(title: "Basal Rate (units/hour)") var basalRate: Double?
    @Property(title: "Control-IQ") var controlIQ: ControlIQAppEnum?
    @Property(title: "Last Bolus (units)") var lastBolusUnits: Double?
    @Property(title: "Last Bolus At") var lastBolusAt: Date?
    @Property(title: "Bolus Outcome Unconfirmed") var outcomeUnconfirmed: Bool?
    @Property(title: "Alert Count") var alertCount: Int?
    @Property(title: "Alerts") var alertTitles: [String]?
    @Property(title: "Pump Connected") var pumpConnected: Bool?
    @Property(title: "Updated At") var updatedAt: Date?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(summary ?? "")") }

    init() {}

    init(_ r: StatusSummaryReport) {
        summary = r.dialog
        currentGlucose = r.glucose.currentMgdl
        lastGlucose = r.glucose.lastMgdl
        glucoseState = GlucoseStateAppEnum(r.glucose.state)
        glucoseTrend = r.glucose.trend.map(GlucoseTrendAppEnum.init)
        glucoseMeasuredAt = r.glucose.measuredAt
        insulinOnBoard = r.insulinOnBoard.current
        insulinRemaining = r.insulinRemaining.current
        batteryPercent = r.battery.current?.percent
        charging = r.battery.current?.isCharging
        basalState = r.basal.current.map(BasalStateAppEnum.init)
        basalRate = r.basal.current.flatMap(BasalStateAppEnum.rate)
        controlIQ = r.controlIQ.current.map(ControlIQAppEnum.init)
        lastBolusUnits = r.lastBolus.units
        lastBolusAt = r.lastBolus.at
        outcomeUnconfirmed = r.lastBolus.outcomeUnconfirmed
        alertCount = r.alerts.known ? r.alerts.alerts.count : nil
        alertTitles = r.alerts.known ? r.alerts.alerts.map(\.title) : nil
        pumpConnected = r.connection.connected
        updatedAt = r.publishedAt
    }
}

// MARK: - Intents

// Each keeps iOS's defaults: it runs without opening the app, and is allowed on a locked iPhone, where the
// Lock Screen widgets show the same values.

struct GetGlucoseIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Glucose" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            The glucose faBolus shows, with its trend and age. A reading past the glucose window is given as stale, \
            and Current Glucose is then empty. A LOW or HIGH reading gives the sensor's limit, marked in Beyond \
            Sensor Range.
            """)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<GlucoseReadingEntity> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.glucoseReady($0, now: $1) })
        let report = GlucoseReport(snapshot, now: StatusSource.now())
        return .result(value: GlucoseReadingEntity(report), dialog: "\(report.dialog)")
    }
}

struct GetGlucoseReadingsIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Glucose Readings" }
    static var description: IntentDescription? {
        IntentDescription("The glucose readings faBolus holds for the last hours, oldest first, up to a day.")
    }

    @Parameter(title: "Hours", default: 3, inclusiveRange: (1, 24)) var hours: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Get glucose readings for the last \(\.$hours) hours")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[GlucosePointEntity]> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.firstReadsArrived($0, now: $1) })
        let report = GlucoseReadingsReport(snapshot, hours: hours, now: StatusSource.now())
        return .result(value: report.readings.map(GlucosePointEntity.init), dialog: "\(report.dialog)")
    }
}

struct GetTimeInRangeIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Time in Range" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Time in range (70 to 180 mg/dL), time below and above, average, GMI and variability over the last \
            hours, as faBolus's statistics card works them out.
            """)
    }

    @Parameter(title: "Hours", default: 24, inclusiveRange: (1, 24)) var hours: Int

    static var parameterSummary: some ParameterSummary { Summary("Get time in range over the last \(\.$hours) hours") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<GlucoseStatisticsEntity> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.firstReadsArrived($0, now: $1) })
        let report = GlucoseStatisticsReport(snapshot, hours: hours, now: StatusSource.now())
        return .result(value: GlucoseStatisticsEntity(report), dialog: "\(report.dialog)")
    }
}

struct GetInsulinOnBoardIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Active Insulin" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Insulin on board, in units, from the pump. Empty when it hasn't been read within the active insulin \
            window.
            """)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double?> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { $0.insulinOnBoardIfFresh(asOf: $1) != nil })
        let report = StatusReports.insulinOnBoard(snapshot, now: StatusSource.now())
        return .result(value: report.current, dialog: "\(report.dialog)")
    }
}

struct GetInsulinRemainingIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Insulin Remaining" }
    static var description: IntentDescription? {
        IntentDescription("The units left in the pump's cartridge. Empty when not read within the pump-status window.")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double?> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { $0.reservoirIfFresh(asOf: $1) != nil })
        let report = StatusReports.insulinRemaining(snapshot, now: StatusSource.now())
        return .result(value: report.current, dialog: "\(report.dialog)")
    }
}

struct GetPumpBatteryIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Pump Battery" }
    static var description: IntentDescription? {
        IntentDescription("The pump's battery, in percent. Empty when not read within the pump-status window.")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int?> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { $0.batteryIfFresh(asOf: $1) != nil })
        let report = StatusReports.battery(snapshot, now: StatusSource.now())
        return .result(value: report.current?.percent, dialog: "\(report.dialog)")
    }
}

struct GetBasalIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Basal Rate" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            The basal rate the pump reports delivering, in units per hour. Empty while delivery is suspended or \
            when not read within the pump-status window; the spoken answer says which.
            """)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double?> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { $0.basalIfFresh(asOf: $1) != nil })
        let report = StatusReports.basal(snapshot, now: StatusSource.now())
        return .result(value: report.current.flatMap(BasalStateAppEnum.rate), dialog: "\(report.dialog)")
    }
}

struct GetControlIQIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Control-IQ State" }
    static var description: IntentDescription? {
        IntentDescription("Whether Control-IQ is off or on, and in Sleep or Exercise. Empty when not read recently.")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ControlIQAppEnum?> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { $0.controlIQIfFresh(asOf: $1) != nil })
        let report = StatusReports.controlIQ(snapshot, now: StatusSource.now())
        return .result(value: report.current.map(ControlIQAppEnum.init), dialog: "\(report.dialog)")
    }
}

struct GetLastBolusIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Last Bolus" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            The last bolus the pump reported, with its time, a bolus being delivered, and whether a bolus's \
            outcome is still unconfirmed.
            """)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LastBolusEntity> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.firstReadsArrived($0, now: $1) })
        let report = LastBolusReport(snapshot, now: StatusSource.now())
        return .result(value: LastBolusEntity(report), dialog: "\(report.dialog)")
    }
}

struct GetAlertsIntent: AppIntent {
    static var title: LocalizedStringResource { "Get Alerts" }
    static var description: IntentDescription? {
        IntentDescription("The alerts faBolus's alert list shows, most severe first.")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[PhoneAlertEntity]> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.firstReadsArrived($0, now: $1) })
        let report = AlertsReport(snapshot, now: StatusSource.now())
        return .result(value: report.alerts.map(PhoneAlertEntity.init), dialog: "\(report.dialog)")
    }
}

struct GetPumpConnectionIntent: AppIntent {
    static var title: LocalizedStringResource { "Is Pump Connected" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Whether faBolus is connected to the pump, and where its glucose is coming from. False when faBolus \
            hasn't updated recently.
            """)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.firstReadsArrived($0, now: $1) })
        let report = ConnectionReport(snapshot, now: StatusSource.now())
        return .result(value: report.connected, dialog: "\(report.dialog)")
    }
}

struct GetCGMStatusIntent: AppIntent {
    static var title: LocalizedStringResource { "Get CGM Status" }
    static var description: IntentDescription? {
        IntentDescription("The pump's CGM state, and when the sensor started and was last calibrated.")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<CGMStatusEntity> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: { FreshSnapshot.firstReadsArrived($0, now: $1) })
        let report = CGMReport(snapshot, now: StatusSource.now())
        return .result(value: CGMStatusEntity(report), dialog: "\(report.dialog)")
    }
}

struct GetStatusIntent: AppIntent {
    static var title: LocalizedStringResource { "Get faBolus Status" }
    static var description: IntentDescription? {
        IntentDescription(
            """
            Everything at once: glucose, active insulin, insulin remaining, battery, basal, Control-IQ, the last \
            bolus, alerts and the pump connection. Says the glucose and anything that needs attention.
            """)
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<PumpStatusEntity> & ProvidesDialog {
        let snapshot = await StatusSource.snapshot(readyWhen: {
            FreshSnapshot.glucoseReady($0, now: $1) && FreshSnapshot.firstReadsArrived($0, now: $1)
        })
        let report = StatusSummaryReport(snapshot, now: StatusSource.now())
        return .result(value: PumpStatusEntity(report), dialog: "\(report.dialog)")
    }
}
