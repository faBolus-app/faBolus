import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The CGM history's events, from the pump's own records: its CGM alerts, the Dexcom sessions started, joined and
/// stopped, and its calibrations, each named and put in its CGM category.
@MainActor
@Suite struct CGMHistoryTests {
    let anchor = PumpClockAnchor(pumpTime: 1_000_000, phoneTime: Date(timeIntervalSince1970: 1_800_000_000))

    func events(_ records: [[UInt8]]) -> [HistoryEvent] {
        HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime).events
    }

    func record(_ typeId: Int, _ sequence: UInt32, _ body: [UInt8] = []) -> [UInt8] {
        ScriptedPump.record(typeId: typeId, pumpTime: 1_000_000 - 100 + sequence, sequence: sequence, body: body)
    }

    @Test func theCGMsRecordsAreNamedAndSorted() {
        let found = events([
            // CGM Alert Activated (171): a calibration request (alert 4), its id a u32.
            record(CgmAlertActivatedHistoryLog.typeId, 1, le32(4)),
            // CGM Alert Activated B (369): sensor expired (alert 13), its id one byte.
            record(CgmAlertActivatedDexHistoryLog.typeId, 2, [13]),
            record(CgmStartSessionHistoryLog.typeId, 3),
            record(CgmJoinSessionG7HistoryLog.typeId, 4),
            // CGM Calibration G7 (438): 132 mg/dL as a u32.
            record(CgmCalibrationG7HistoryLog.typeId, 5, le32(132)),
            // CGM Calibration (160): its value a u16 at byte 22.
            record(CgmCalibrationHistoryLog.typeId, 6, [UInt8](repeating: 0, count: 12) + le16(98)),
            record(CgmBleCalibrationEvtG7HistoryLog.typeId, 7, [1]),
            record(CgmBleCalibrationEvtG7HistoryLog.typeId, 8, [0]),
            record(CgmStopSessionG7HistoryLog.typeId, 9)
        ])
        #expect(
            found.map(\.category) == [
                .cgmSession, .cgmCalibration, .cgmCalibration, .cgmCalibration, .cgmCalibration, .cgmSession,
                .cgmSession, .cgmAlert, .cgmAlert
            ])
        #expect(
            Array(found.map(\.title).prefix(7)) == [
                "Sensor session stopped", "Sensor didn't take the calibration", "Sensor took the calibration",
                "CGM calibrated", "CGM calibrated", "Sensor session joined", "Sensor session started"
            ])
        #expect(found[3].detail == "BG 98 mg/dL" && found[4].detail == "BG 132 mg/dL")
        #expect(found[7].title == (CGMAlertStatusResponse.name(for: 13)?.title ?? "CGM alert"))
        #expect(found[8].title == (CGMAlertStatusResponse.name(for: 4)?.title ?? "CGM alert"))
    }

    /// A calibration value no BG could be says nothing rather than a number.
    @Test func anImpossibleCalibrationValueIsLeftOut() {
        let found = events([record(CgmCalibrationG7HistoryLog.typeId, 1, le32(0))])
        #expect(found.first?.title == "CGM calibrated" && found.first?.detail == "")
    }
}
