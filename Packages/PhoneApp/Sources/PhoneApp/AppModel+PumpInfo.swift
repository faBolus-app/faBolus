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
    /// notification or its alarm's Stop. Nothing is sent to the pump, whose own alarm goes on until it is dismissed
    /// from the Alerts tab or the notification; the notification stays while the pump reports the alarm.
    public func acknowledgeAlarmScreen(_ alarm: FullScreenAlarm) async {
        await alerts.acknowledge(alarm.identifier)
    }
}
