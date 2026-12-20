import Alerts
import Foundation
import faBolusCore

// MARK: - Pump information and its user guide

extension AppModel {
    /// The pump's information screen opens from its settings: a pump whose display is the phone, which has no
    /// screen of its own to show its serial and software on. Never a t:slim.
    public var offersPumpInfo: Bool { showsPumpStateCard }

    /// Reads the pump's version again, when its information screen opens. A read that doesn't come back keeps the
    /// last one: the serial and software only change with a software update, which a fresh read then shows.
    public func refreshPumpInfo() async {
        guard offersPumpInfo, !pumpVersionReading else { return }
        pumpVersionReading = true
        defer { pumpVersionReading = false }
        if let info = await session.readPumpVersion() { pumpVersionInfo = info }
    }

    /// Each processor's software as the pump last reported it, read once a connection; nil until one is read, on a
    /// pump not offered the screen, and once the pump is forgotten.
    public var pumpSoftwareVersions: PumpSoftwareVersions? { offersPumpInfo ? pump.pumpSoftware?.value : nil }

    /// The paired pump's own user guide on its maker's site, for a model faBolus links one for (a Mobi).
    public var pumpUserGuideURL: URL? { pairing.flatMap { PumpUserGuide.url(for: $0.model) } }
}

// MARK: - The pump's CGM alert levels on the chart

/// One of the pump's CGM alert levels, for a line on the chart.
public struct ChartAlertLevel: Sendable, Hashable, Identifiable {
    public let kind: PumpCGMGlucoseAlertKind
    public let mgdl: Int
    public var id: PumpCGMGlucoseAlertKind { kind }
}

extension AppModel {
    /// The chart offers the pump's CGM alert levels on a pump whose CGM alerts are set from the phone.
    public var offersChartAlertLevels: Bool { offersPumpCGMAlerts }

    /// The pump's high and low CGM alert levels the chart draws: each alert that is on, as the pump last reported
    /// it, while the setting is on. Display only.
    public var chartAlertLevels: [ChartAlertLevel] {
        guard settings.showPumpCGMAlertLimits, offersChartAlertLevels, let alerts = pumpCGMGlucoseAlerts else {
            return []
        }
        return [PumpCGMGlucoseAlertKind.high, .low].compactMap { kind in
            let alert = alerts.alert(kind)
            return alert.enabled ? ChartAlertLevel(kind: kind, mgdl: alert.thresholdMgdl) : nil
        }
    }

    /// Reads the pump's CGM alerts for the chart when it is to draw them and none has been read yet. Their
    /// screens read them again as they open, and each save reads them after it.
    public func readChartAlertLevelsIfNeeded() async {
        guard settings.showPumpCGMAlertLimits, offersChartAlertLevels, pumpCGMGlucoseAlerts == nil else { return }
        await refreshPumpCGMAlerts()
    }
}

// MARK: - The full-screen alarm

extension AppModel {
    /// The pump alarm to show full screen while the app is in front (`AlertEngine.fullScreenAlarm`), on a pump whose
    /// display is the phone. A malfunction's own message comes first: one cover at a time.
    public var alarmScreen: FullScreenAlarm? {
        guard display.capabilities.controls == .phoneIsDisplay, malfunctionScreen == nil else { return nil }
        return alertSnapshot?.fullScreenAlarm
    }

    /// The user acknowledged the full-screen alarm: the alert pipeline takes it as acknowledged, as from its
    /// notification or its alarm's Stop, and then the pump is sent its dismissal the way the Alerts tab's Dismiss
    /// sends it (`PumpSession.dismiss`), as Tandem's Mobi app's alarm sheet does, so a pump with no screen isn't
    /// left holding an alarm the user has seen. The local acknowledgement stands whatever the pump answers: an
    /// alarm it keeps stays in the Alerts tab, its row saying so as after the tab's own Dismiss, to clear from
    /// there. Nil when nothing was sent: the pump no longer reports the alarm, or a clear of it is under way.
    @discardableResult
    public func acknowledgeAlarmScreen(_ alarm: FullScreenAlarm) async -> DismissOutcome? {
        await alerts.acknowledge(alarm.identifier)
        // The alarm as the session last read it: whether the pump takes a clear from the phone may have changed. One
        // the pump no longer reports is sent nothing, as the Alerts tab sends only for a row it lists.
        let same = { (alert: PumpAlert) in alert.kind == .alarm && alert.id == alarm.alert.id && !alert.isMalfunction }
        guard let current = pump.alerts?.value.first(where: same), pump.capabilities.acknowledgesAlertsOnDismiss,
            current.remoteClear == .available
        else { return nil }
        return await sendClear(current)
    }
}
