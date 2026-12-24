import Alerts
import Foundation
import StatusContent
import faBolusCore

/// The status snapshot from what the app shows, and when to ask WidgetKit to re-read it.
public enum StatusPublisher {
    /// The most points a snapshot carries for a sparkline (two hours at five minutes).
    public static let maxPoints = 24

    @MainActor public static func snapshot(
        display: PumpState, provenance: GlucoseProvenance, sourceName: String?, history: [GlucoseReading],
        lastAutoCorrection: Date?, settings: AppSettings, freshness: FreshnessThresholds, paired: Bool = false,
        alerts: [ActiveAlert] = [], bolusBlock: BolusBlock? = nil, boluses: [BolusMarker] = [],
        controlIQAutomated: ControlIQActivity? = nil, now: Date
    ) -> StatusSnapshot {
        let day = points(history, hours: 24, now: now)
        let recent = points(history, hours: 2, now: now).suffix(maxPoints)
        // Only what the pump's plan decides low from, so the widgets decide it as the dashboard does.
        let gaugeLow = display.capabilities.readPlan.cartridgeLow == .gauge
        return StatusSnapshot(
            glucose: display.glucose, glucoseSourceName: provenance.isFailover ? sourceName : nil,
            insulinOnBoard: display.insulinOnBoard, reservoirUnits: display.reservoirUnits,
            cartridgeGauge: gaugeLow ? display.cartridgeGauge : nil,
            insulinLowThresholdUnits: gaugeLow ? nil : display.insulinLowThresholdUnits,
            battery: display.battery, basal: display.basalDeliveryState, controlIQ: display.controlIQ,
            lastBolus: lastBolus(display.lastBolus, history: LastBolus.newestRecord(boluses, now: now)),
            runningBolus: display.bolusState.flatMap { o in
                guard case .inProgress(let entry) = o.value else { return nil }
                return o.map { _ in RunningBolus(units: entry.programmedUnits) }
            },
            lastAutoCorrection: lastAutoCorrection,
            connected: display.link.isConnected, publishedAt: now, recent: Array(recent), freshness: freshness,
            unit: settings.glucoseUnit, showUnitLabel: settings.showGlucoseUnitLabels,
            plotFloorMgdl: settings.glucosePlotFloor, plotCeilingMgdl: settings.glucosePlotCeiling,
            plotStyle: settings.glucosePlotStyle,
            details: StatusSnapshot.Details(
                link: display.link, paired: paired, lastBolus: display.lastBolus,
                historyBolus: LastBolus.newestRecord(boluses, now: now),
                bolusOutcomeUnconfirmed: bolusOutcomeUnconfirmed(bolusBlock),
                alerts: shownAlerts(alerts).map {
                    StatusSnapshot.Alert(
                        title: $0.title, body: $0.body, severity: $0.severity, fromPump: $0.pumpAlert != nil)
                },
                cgmDisplay: display.cgmDisplay, cgmSessionActive: display.cgmSessionActive,
                cgmSessionTimes: display.cgmSessionTimes, insulinPlus: display.insulinPlus, day: day),
            controlIQAutomated: controlIQAutomated)
    }

    /// The pump's readings `previous` has where `snapshot` has none, each with its own times, so it is judged
    /// stale on them like any reading. Not the link, a running bolus, the alerts or the day of glucose: the
    /// link and a bolus are only what this process sees, and the alerts and history are restored from disk.
    static func carrying(_ previous: StatusSnapshot, into snapshot: StatusSnapshot) -> StatusSnapshot {
        var s = snapshot
        if s.glucose == nil, let glucose = previous.glucose {
            s.glucose = glucose
            s.glucoseSourceName = previous.glucoseSourceName
        }
        s.insulinOnBoard = s.insulinOnBoard ?? previous.insulinOnBoard
        // The gauge and low level only with the level they came with: a gauge status the pump stopped naming
        // is dropped on purpose, and mustn't come back beside a newer level.
        if s.reservoirUnits == nil {
            s.reservoirUnits = previous.reservoirUnits
            s.cartridgeGauge = previous.cartridgeGauge
            s.insulinLowThresholdUnits = previous.insulinLowThresholdUnits
        }
        s.battery = s.battery ?? previous.battery
        s.basal = s.basal ?? previous.basal
        // With who started it, which goes with that read: after a relaunch neither is known until the next one.
        if s.controlIQ == nil {
            s.controlIQ = previous.controlIQ
            s.controlIQAutomated = previous.controlIQAutomated
        }
        s.lastBolus = s.lastBolus ?? previous.lastBolus
        s.lastAutoCorrection = s.lastAutoCorrection ?? previous.lastAutoCorrection
        if let old = previous.details, var details = s.details {
            details.lastBolus = details.lastBolus ?? old.lastBolus
            details.historyBolus = details.historyBolus ?? old.historyBolus
            details.cgmDisplay = details.cgmDisplay ?? old.cgmDisplay
            details.cgmSessionActive = details.cgmSessionActive ?? old.cgmSessionActive
            details.cgmSessionTimes = details.cgmSessionTimes ?? old.cgmSessionTimes
            details.insulinPlus = details.insulinPlus ?? old.insulinPlus
            s.details = details
        }
        return s
    }

    /// The Live Activity's Last bolus: the newer of the pump's status and its history (`LastBolus`), timed
    /// from when it started or was recorded.
    static func lastBolus(_ status: Observed<DoseEntry>?, history: RecordedBolus?) -> Observed<Double>? {
        guard let last = LastBolus.newest(status: status?.value, history: history) else { return nil }
        if !last.fromHistory, let status { return status.map { _ in last.units } }
        return Observed(last.units, measuredAt: last.at, receivedAt: last.at)
    }

    /// The blocks that mean a bolus's outcome isn't known for sure: an unknown outcome, or a record that
    /// can't be read or saved. Another bolus going, or no durable store at all, isn't one.
    static func bolusOutcomeUnconfirmed(_ block: BolusBlock?) -> Bool {
        switch block {
        case .unknownOutcome, .ledgerUnreadable, .outcomeNotSaved: return true
        case .noDurableStore, .bolusInProgress, .recordsNotRead, nil: return false
        }
    }

    /// The app's alert list, most severe first, keeping the list's order within a severity.
    static func shownAlerts(_ alerts: [ActiveAlert]) -> [ActiveAlert] {
        alerts.enumerated().sorted {
            $0.element.severity != $1.element.severity
                ? $0.element.severity > $1.element.severity : $0.offset < $1.offset
        }.map(\.element)
    }

    /// The readings of the last `hours`, oldest first.
    public static func points(_ history: [GlucoseReading], hours: Int, now: Date) -> [StatusSnapshot.Point] {
        history.filter { $0.date <= now && $0.date >= now.addingTimeInterval(-Double(hours) * 3600) }
            .map { StatusSnapshot.Point(t: $0.date, mgdl: $0.mgdl) }
    }

    /// The widgets re-read when what they show changed: a new glucose reading at once, another value at most
    /// once a minute, and otherwise every few minutes so the publish time stays recent. In between, each
    /// widget's timeline ages its values by itself. A re-read of an unchanged value (a new receive time) is
    /// not a change, so routine pump reads don't spend WidgetKit's reload budget.
    public static func needsReload(
        _ snapshot: StatusSnapshot, last: (snapshot: StatusSnapshot, at: Date)?, now: Date
    ) -> Bool {
        guard let last else { return true }
        let elapsed = now.timeIntervalSince(last.at)
        if elapsed >= 5 * 60 { return true }
        if snapshot.glucose?.withoutReceiveTime != last.snapshot.glucose?.withoutReceiveTime { return true }
        // A bolus starting, ending or changing shows at once: the Live Activity says so to anyone who can see
        // it, and a short bolus could be over within the minute.
        if snapshot.runningBolus?.value != last.snapshot.runningBolus?.value { return true }
        return elapsed >= 60 && snapshot.drawn != last.snapshot.drawn
    }

    /// The Live Activity is updated on the same rule, and at once when its layout, its controls or its
    /// alerts change: a tap's answer can't wait a minute.
    public static func needsLiveActivityUpdate(
        _ content: LiveActivityContent, last: (content: LiveActivityContent, at: Date)?, now: Date
    ) -> Bool {
        guard let last, last.content.layout == content.layout, last.content.panel == content.panel,
            last.content.alerts == content.alerts
        else { return true }
        return needsReload(content.snapshot, last: (last.content.snapshot, last.at), now: now)
    }
}
