import Foundation
import faBolusCore

/// What the app publishes through the App Group for its widgets, its Live Activity and its Siri and
/// Shortcuts actions. None of them can reach the pump, and widgets render ahead of time, so every value
/// carries its measurement time and the snapshot carries the phone's freshness windows: a widget decides at
/// its entry's date, exactly as the phone would at that moment, whether a value is still current. A value the
/// pump never reported is absent, never zero.
public struct StatusSnapshot: Codable, Sendable, Hashable {
    public struct Point: Codable, Sendable, Hashable {
        public var t: Date
        public var mgdl: Int
        public init(t: Date, mgdl: Int) {
            self.t = t
            self.mgdl = mgdl
        }
    }

    /// The glucose the phone shows: the pump's, or the backup source's when the pump's is stale.
    public var glucose: Observed<PumpGlucose>?
    /// The backup source's name while it supplies `glucose`.
    public var glucoseSourceName: String?
    public var insulinOnBoard: Observed<Double>?
    public var reservoirUnits: Observed<Double>?
    /// The cartridge gauge's status, only from a pump whose plan takes low and empty from it; `nil` from a
    /// snapshot written before it was sent.
    public var cartridgeGauge: Observed<CartridgeGauge>?
    /// The pump's low-insulin level, only from a pump whose plan marks the cartridge low below it.
    public var insulinLowThresholdUnits: Observed<Double>?
    public var battery: Observed<PumpBattery>?
    public var basal: Observed<BasalDeliveryState>?
    public var controlIQ: Observed<ControlIQStatus>?
    public var lastBolus: Observed<Double>?
    /// A bolus the pump is delivering, from any surface (its own screen, the phone, a remote), when it was
    /// last read; `nil` when none is, or from a snapshot written before it was sent.
    public var runningBolus: Observed<RunningBolus>?
    /// When Control-IQ last auto-corrected, from the pump's history; `nil` when none is known.
    public var lastAutoCorrection: Date?
    /// The pump link was up when this was published.
    public var connected: Bool
    public var publishedAt: Date
    /// Recent readings, oldest first, for a sparkline.
    public var recent: [Point]
    public var freshness: FreshnessThresholds
    public var unit: GlucoseUnit
    public var showUnitLabel: Bool
    /// The phone's plot range, which every plot draws in; `nil` from a snapshot written before it was sent.
    public var plotFloorMgdl: Int?
    public var plotCeilingMgdl: Int?
    /// Dots or a line; `nil` from a snapshot written before it was sent, drawn in the default style.
    public var plotStyle: GlucosePlotStyle?
    /// What Siri and Shortcuts read and no widget draws; `nil` from a snapshot written before it was sent.
    public var details: Details?
    /// The Exercise or Sleep a Focus or a Shortcut started through faBolus, when the app published this; `nil`
    /// otherwise, always on a pump with its own screen. Drawn only while `controlIQ` still reports it.
    public var controlIQAutomated: ControlIQActivity?
    /// The pump's activities are switched from the phone, so a running Exercise or Sleep is marked whoever started
    /// it; `nil` from a snapshot written before it was sent, or from a pump with its own screen.
    public var controlIQActivityMarked: Bool?

    public init(
        glucose: Observed<PumpGlucose>? = nil, glucoseSourceName: String? = nil,
        insulinOnBoard: Observed<Double>? = nil, reservoirUnits: Observed<Double>? = nil,
        cartridgeGauge: Observed<CartridgeGauge>? = nil, insulinLowThresholdUnits: Observed<Double>? = nil,
        battery: Observed<PumpBattery>? = nil, basal: Observed<BasalDeliveryState>? = nil,
        controlIQ: Observed<ControlIQStatus>? = nil, lastBolus: Observed<Double>? = nil,
        runningBolus: Observed<RunningBolus>? = nil, lastAutoCorrection: Date? = nil, connected: Bool = false,
        publishedAt: Date, recent: [Point] = [],
        freshness: FreshnessThresholds = .standard, unit: GlucoseUnit = .mgdl, showUnitLabel: Bool = false,
        plotFloorMgdl: Int? = nil, plotCeilingMgdl: Int? = nil, plotStyle: GlucosePlotStyle? = nil,
        details: Details? = nil, controlIQAutomated: ControlIQActivity? = nil, controlIQActivityMarked: Bool? = nil
    ) {
        self.glucose = glucose
        self.glucoseSourceName = glucoseSourceName
        self.insulinOnBoard = insulinOnBoard
        self.reservoirUnits = reservoirUnits
        self.cartridgeGauge = cartridgeGauge
        self.insulinLowThresholdUnits = insulinLowThresholdUnits
        self.battery = battery
        self.basal = basal
        self.controlIQ = controlIQ
        self.lastBolus = lastBolus
        self.runningBolus = runningBolus
        self.lastAutoCorrection = lastAutoCorrection
        self.connected = connected
        self.publishedAt = publishedAt
        self.recent = recent
        self.freshness = freshness
        self.unit = unit
        self.showUnitLabel = showUnitLabel
        self.plotFloorMgdl = plotFloorMgdl
        self.plotCeilingMgdl = plotCeilingMgdl
        self.plotStyle = plotStyle
        self.details = details
        self.controlIQAutomated = controlIQAutomated
        self.controlIQActivityMarked = controlIQActivityMarked
    }

    /// The plot range to draw in, made safe; the defaults when the snapshot has none.
    public var plotBounds: (floor: Int, ceiling: Int) {
        GlucosePlotScale.resolve(storedFloor: plotFloorMgdl, storedCeiling: plotCeilingMgdl)
    }

    // MARK: Glucose

    /// How the glucose reads at `now`: current, stale (shown marked), or hidden (past the hide window,
    /// shown as "--"). Staleness is from the measurement time, never the time it was published.
    public enum GlucosePresentation: Sendable, Hashable {
        case none
        case current(PumpGlucose)
        case stale(PumpGlucose, measuredAt: Date)
        case hidden
    }

    public func glucosePresentation(asOf now: Date) -> GlucosePresentation {
        guard let glucose else { return .none }
        guard glucose.isStale(after: freshness.glucoseStaleAfter, now: now) else { return .current(glucose.value) }
        if let hide = freshness.glucoseHideAfter, let age = glucose.age(now: now),
            age >= max(hide, freshness.glucoseStaleAfter)
        {
            return .hidden
        }
        // A reading whose age can't be known (dated in the future) is stale, never hidden: its age is shown.
        return .stale(glucose.value, measuredAt: glucose.measuredAt)
    }

    // MARK: Pump values

    /// Reservoir units while the pump's report is current at `now` (the pump-status window).
    public func reservoirIfFresh(asOf now: Date) -> Double? {
        reservoirUnits?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
    }

    /// The cartridge at `now` as the phone's dashboard shows it (`CartridgeShown`), on the pump-status window.
    /// Only one of the gauge and the low-insulin level is ever published, the one the pump's plan decides low
    /// from, so which is there says where low comes from.
    public func cartridge(asOf now: Date) -> CartridgeShown {
        let window = freshness.pumpStatusStaleAfter
        return CartridgeShown(
            levelUnits: reservoirIfFresh(asOf: now),
            plus: details?.insulinPlus?.valueIfFresh(within: window, now: now) == true,
            lowFrom: cartridgeGauge != nil ? .gauge : .threshold,
            gauge: cartridgeGauge?.valueIfFresh(within: window, now: now),
            lowThresholdUnits: insulinLowThresholdUnits?.valueIfFresh(within: window, now: now))
    }

    /// The cartridge as a widget or the Live Activity writes it ("0 U · Empty", "30 U · Low"), while the
    /// level is current at `now`.
    public func reservoirText(asOf now: Date) -> String? {
        let shown = cartridge(asOf: now)
        guard let units = shown.unitsText else { return nil }
        guard shown.isLow else { return units }
        return "\(units) · \(shown.status ?? "Low")"
    }

    /// Battery while the pump's report is current at `now` (the pump-status window).
    public func batteryIfFresh(asOf now: Date) -> PumpBattery? {
        battery?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
    }

    /// Basal delivery while the pump's report is current at `now` (the pump-status window).
    public func basalIfFresh(asOf now: Date) -> BasalDeliveryState? {
        basal?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)
    }

    /// Control-IQ's state while the pump's report is current at `now`, on the window of the 10-minute reads
    /// that bring it (`settingsStatusStaleAfter`).
    public func controlIQIfFresh(asOf now: Date) -> ControlIQStatus? {
        controlIQ?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    /// The Exercise or Sleep Control-IQ's report at `now` shows running, whoever started it, on a pump whose
    /// activities are marked: a report gone stale draws no mark.
    public func controlIQActivityIfFresh(asOf now: Date) -> ControlIQActivity? {
        guard controlIQActivityMarked == true || controlIQAutomated != nil,
            let running = controlIQIfFresh(asOf: now)?.activity, running != .normal
        else { return nil }
        return running
    }

    /// The activity a Focus or a Shortcut started, while Control-IQ's report at `now` is current and still shows
    /// it: a report gone stale, or showing it ended, draws no mark.
    public func controlIQAutomatedIfFresh(asOf now: Date) -> ControlIQActivity? {
        guard let automated = controlIQAutomated, controlIQIfFresh(asOf: now)?.activity == automated else {
            return nil
        }
        return automated
    }

    /// Active insulin on its own window, the one the dose path uses, so the widget never shows an IOB the
    /// phone would refuse to dose from.
    public func insulinOnBoardIfFresh(asOf now: Date) -> Double? {
        insulinOnBoard?.valueIfFresh(within: freshness.insulinOnBoardStaleAfter, now: now)
    }

    /// When each value shown stops being current, so a widget timeline re-renders at the moment it should.
    /// A value with no trustworthy time has no crossing: it is already shown as unknown.
    public func decayCrossings(asOf now: Date) -> [Date] {
        func crossing<V>(_ o: Observed<V>?, _ window: TimeInterval) -> Date? {
            guard let o, o.age(now: now) != nil, window.isFinite else { return nil }
            return o.agedFrom.addingTimeInterval(window)
        }
        var out = [
            crossing(glucose, freshness.glucoseStaleAfter),
            crossing(reservoirUnits, freshness.pumpStatusStaleAfter),
            crossing(cartridgeGauge, freshness.pumpStatusStaleAfter),
            crossing(insulinLowThresholdUnits, freshness.pumpStatusStaleAfter),
            crossing(battery, freshness.pumpStatusStaleAfter),
            crossing(basal, freshness.pumpStatusStaleAfter),
            crossing(controlIQ, freshness.settingsStatusStaleAfter),
            crossing(insulinOnBoard, freshness.insulinOnBoardStaleAfter)
        ]
        if let hide = freshness.glucoseHideAfter {
            out.append(crossing(glucose, max(hide, freshness.glucoseStaleAfter)))
        }
        return out.compactMap { $0 }.filter { $0 > now }.sorted()
    }

    /// The app stopped publishing long enough ago that "connected" can't be believed. A connected app in the
    /// background publishes when the pump wakes it, and re-reads status every 4 minutes, so this window
    /// holds two of those reads and some slack: it trips only once the app has been killed or suspended,
    /// or has stopped hearing from the pump, for a while. Glucose goes stale on its own window, from its
    /// measurement time.
    public func isPublisherStale(asOf now: Date) -> Bool {
        now.timeIntervalSince(publishedAt) > Self.publisherStaleAfter
    }

    public static let publisherStaleAfter: TimeInterval = 10 * 60

    /// The link was up at the last publish and the app is still publishing.
    public func isConnected(asOf now: Date) -> Bool { connected && !isPublisherStale(asOf: now) }

    /// Sample data for the widget gallery.
    public static func placeholder(now: Date = Date()) -> StatusSnapshot {
        StatusSnapshot(
            glucose: Observed(PumpGlucose(mgdl: 124, trend: .flat), measuredAt: now, receivedAt: now),
            insulinOnBoard: Observed(1.2, measuredAt: now, receivedAt: now),
            reservoirUnits: Observed(142, measuredAt: now, receivedAt: now),
            battery: Observed(PumpBattery(percent: 80, isCharging: false), measuredAt: now, receivedAt: now),
            lastBolus: Observed(2.5, measuredAt: now.addingTimeInterval(-1800), receivedAt: now),
            connected: true, publishedAt: now,
            recent: (0..<24).map {
                Point(t: now.addingTimeInterval(Double($0 - 24) * 300), mgdl: 110 + ($0 % 6) * 8)
            })
    }
}

/// A bolus the pump is delivering. The pump's bolus status gives the dose, not how much has gone in yet.
public struct RunningBolus: Codable, Sendable, Hashable {
    public var units: Double
    public init(units: Double) { self.units = units }
}

extension StatusSnapshot {
    /// How long after it was read a running bolus is shown. While a bolus goes the phone reads the pump's
    /// bolus status at least every minute, so a read this old means the phone stopped hearing from the
    /// pump, and the bolus may have ended since.
    public static let runningBolusShownFor: TimeInterval = 3 * 60

    /// The bolus going at `now`, if one was read recently enough to say so.
    public func runningBolus(asOf now: Date) -> RunningBolus? {
        guard let b = runningBolus, let age = b.age(now: now), age <= Self.runningBolusShownFor else { return nil }
        return b.value
    }
}

extension StatusSnapshot {
    /// What a widget or the Live Activity draws from the snapshot: without the times values were received
    /// or the snapshot was published, so a re-read of an unchanged value isn't a change.
    public var drawn: StatusSnapshot {
        var s = self
        s.glucose = glucose?.withoutReceiveTime
        s.insulinOnBoard = insulinOnBoard?.withoutReceiveTime
        s.reservoirUnits = reservoirUnits?.withoutReceiveTime
        s.cartridgeGauge = cartridgeGauge?.withoutReceiveTime
        s.insulinLowThresholdUnits = insulinLowThresholdUnits?.withoutReceiveTime
        s.battery = battery?.withoutReceiveTime
        s.basal = basal?.withoutReceiveTime
        s.controlIQ = controlIQ?.withoutReceiveTime
        s.lastBolus = lastBolus?.withoutReceiveTime
        s.runningBolus = runningBolus?.withoutReceiveTime
        s.publishedAt = .distantPast
        // Nothing a widget draws, so a change in it spends none of WidgetKit's reload budget.
        s.details = nil
        return s
    }
}

extension Observed {
    /// The value with its receive time set to its measurement time.
    public var withoutReceiveTime: Observed {
        var o = self
        o.receivedAt = measuredAt
        return o
    }
}

extension StatusSnapshot {
    /// What the app knows besides what the widgets draw, so a Siri or Shortcuts action answers from the App
    /// Group alone, whether or not the app is running. Every reading keeps its measurement time, judged by the
    /// snapshot's windows like the rest. The Live Activity's updates leave it out (ActivityKit's 4 KB).
    public struct Details: Codable, Sendable, Hashable {
        /// The pump link when this was published; `isConnected(asOf:)` says whether it can still be believed.
        public var link: PumpLinkState
        /// A pump is paired.
        public var paired: Bool
        /// The last bolus the pump's status reported, timed from its start, with the units asked for and the
        /// units the pump says went in. The pump is asked for it only after a bolus the phone delivered.
        public var lastBolus: Observed<DoseEntry>?
        /// The newest bolus in the pump's history the phone holds, from any source (the pump's own screen
        /// too), with the units it delivered, timed when the pump recorded it.
        public var historyBolus: RecordedBolus?
        /// A bolus's outcome isn't confirmed (unknown, or its record can't be read or saved): new boluses
        /// are blocked until pump history settles it or the user confirms on the pump.
        public var bolusOutcomeUnconfirmed: Bool
        /// The alerts the app's alert list shows, most severe first.
        public var alerts: [Alert]
        /// The pump's CGM state from its home screen.
        public var cgmDisplay: Observed<PumpCGMDisplay>?
        public var cgmSessionActive: Observed<Bool>?
        public var cgmSessionTimes: Observed<PumpCGMSessionTimes>?
        /// The pump's home screen shows a "+" before the cartridge's units.
        public var insulinPlus: Observed<Bool>?
        /// The day of glucose the app's chart and statistics use, oldest first.
        public var day: [Point]

        public init(
            link: PumpLinkState = .disconnected, paired: Bool = false, lastBolus: Observed<DoseEntry>? = nil,
            historyBolus: RecordedBolus? = nil, bolusOutcomeUnconfirmed: Bool = false, alerts: [Alert] = [],
            cgmDisplay: Observed<PumpCGMDisplay>? = nil,
            cgmSessionActive: Observed<Bool>? = nil, cgmSessionTimes: Observed<PumpCGMSessionTimes>? = nil,
            insulinPlus: Observed<Bool>? = nil, day: [Point] = []
        ) {
            self.link = link
            self.paired = paired
            self.lastBolus = lastBolus
            self.historyBolus = historyBolus
            self.bolusOutcomeUnconfirmed = bolusOutcomeUnconfirmed
            self.alerts = alerts
            self.cgmDisplay = cgmDisplay
            self.cgmSessionActive = cgmSessionActive
            self.cgmSessionTimes = cgmSessionTimes
            self.insulinPlus = insulinPlus
            self.day = day
        }
    }

    /// One alert the app is showing.
    public struct Alert: Codable, Sendable, Hashable {
        public var title: String
        public var body: String
        public var severity: AlertSeverity
        /// It mirrors a notification the pump is showing.
        public var fromPump: Bool

        public init(title: String, body: String, severity: AlertSeverity, fromPump: Bool) {
            self.title = title
            self.body = body
            self.severity = severity
            self.fromPump = fromPump
        }
    }
}

/// The snapshot's copy in the App Group, which the widgets and the Siri and Shortcuts actions read. The key
/// keeps its first name, so a snapshot saved before the rename still loads.
/// `@unchecked Sendable`: UserDefaults is thread-safe.
public struct StatusSnapshotStore: @unchecked Sendable {
    public static let snapshotKey = "widgetSnapshot.v2"
    /// The App Group, from the target's Info.plist (`AppGroupIdentifier`, set from the bundle ID), so a
    /// self-builder's own bundle ID needs no code change.
    public static var appGroupID: String {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? "group.com.fabolus.app"
    }

    private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = UserDefaults(suiteName: StatusSnapshotStore.appGroupID)) {
        self.defaults = defaults
    }

    public func save(_ snapshot: StatusSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: Self.snapshotKey)
    }

    public func load() -> StatusSnapshot? {
        guard let data = defaults?.data(forKey: Self.snapshotKey) else { return nil }
        return try? JSONDecoder().decode(StatusSnapshot.self, from: data)
    }
}

/// The app's URLs the widgets and Live Activity open.
public enum DeepLink {
    public static let scheme = "fabolus"
    public static let open = URL(string: "fabolus://open")!
}
