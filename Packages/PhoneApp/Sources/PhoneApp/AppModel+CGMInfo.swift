import Foundation
import faBolusCore

// MARK: - The pump's CGM details and history

extension AppModel {
    /// The CGM details Tandem's Mobi app shows on its CGM info screen that faBolus already reads from the pump, on a
    /// pump whose sensor is managed from the phone: the sensor, its session and warm-up, when it started, its time
    /// left, its last calibration, and a G6's transmitter ID and battery. A row the pump hasn't reported is left out;
    /// nothing new is read for it. None for a t:slim.
    public var cgmInfoRows: [CGMInfoRow] {
        guard managesPumpCGM else { return [] }
        let shown = pumpDisplay(now: now)
        let session = pump.cgmSession
        var rows: [CGMInfoRow] = []
        func add(_ label: String, _ value: String?) {
            if let value { rows.append(CGMInfoRow(label: label, value: value)) }
        }
        add(CGMInfoCopy.sensor, session.map { CGMInfoCopy.sensorName($0.value.sensor) })
        let running = pump.cgmSessionRunning?.value
        add(
            CGMInfoCopy.session,
            running.map { CGMInfoCopy.sessionState(running: $0, active: pump.cgmSessionActive?.value) })
        // Status C's warm-up, counted down from when it was read, while the session runs.
        if let session, running == true, let left = session.value.warmUpSecondsRemaining {
            let remaining = session.agedFrom.addingTimeInterval(TimeInterval(left)).timeIntervalSince(now)
            add(CGMInfoCopy.warmUp, remaining > 0 ? CGMInfoCopy.warmUpLeft(seconds: remaining) : nil)
        }
        add(CGMInfoCopy.started, shown.sensorStarted)
        add(CGMInfoCopy.timeLeft, shown.sensorTimeRemaining)
        add(CGMInfoCopy.lastCalibration, shown.lastCalibration)
        if session?.value.sensor == .g6 {
            add(CGMInfoCopy.transmitterID, pump.cgmHardwareInfo?.value)
            add(CGMInfoCopy.transmitterBattery, shown.transmitterBattery)
        }
        return rows
    }

    /// The CGM history, as Tandem's Mobi app's CGM History lists it: the pump's CGM alerts, sensor sessions and
    /// calibrations from the pump history faBolus already keeps, newest first, on a pump whose sensor is managed from
    /// the phone. Read only, and nothing more is read from the pump for it. None for a t:slim.
    public var cgmHistory: [HistoryEvent] {
        guard managesPumpCGM else { return [] }
        return logbook.filter { HistoryEvent.Category.cgmCases.contains($0.category) }
    }
}
