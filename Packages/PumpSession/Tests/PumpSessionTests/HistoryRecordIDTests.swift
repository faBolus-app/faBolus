import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// Each value kept from the pump's history names the record it came from, under the paired pump's serial.
@MainActor
@Suite struct HistoryRecordIDTests {
    private let anchor = PumpClockAnchor(pumpTime: 1_000_000, phoneTime: Date(timeIntervalSince1970: 1_800_000_000))

    private var records: [[UInt8]] {
        func raw(_ type: Int, _ sequence: UInt32, _ body: [UInt8] = []) -> [UInt8] {
            ScriptedPump.record(typeId: type, pumpTime: 999_000 + sequence, sequence: sequence, body: body)
        }
        return [
            raw(
                BolusCompletedHistoryLog.typeId, 1,
                ScriptedPump.bolusCompletedBody(bolusId: 12, completionStatus: 0, iob: 0, delivered: 0.5, requested: 2)),
            raw(
                CarbEnteredHistoryLog.typeId, 2,
                Array(withUnsafeBytes(of: Float(30).bitPattern.littleEndian, Array.init))),
            raw(PumpingSuspendedHistoryLog.typeId, 3), raw(PumpingResumedHistoryLog.typeId, 4),
            raw(CartridgeFilledHistoryLog.typeId, 5), raw(CannulaFilledHistoryLog.typeId, 6),
            raw(CgmStartSessionHistoryLog.typeId, 7), raw(CgmJoinSessionHistoryLog.typeId, 8),
            raw(TubingFilledHistoryLog.typeId, 9)
        ]
    }

    private func id(_ sequence: UInt32) -> PumpRecordID {
        PumpRecordID(pump: 77, sequence: sequence, pumpTime: 999_000 + sequence)
    }

    @Test func valuesNameTheirRecords() {
        let batch = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: 77)
        #expect(batch.boluses.map(\.record) == [id(1)] && batch.boluses.first?.requestedUnits == 2)
        #expect(batch.carbs.map(\.record) == [id(2)] && batch.carbs.first?.grams == 30)
        #expect(batch.deliveryChanges.map(\.record) == [id(3), id(4)])
    }

    /// Joining a session isn't a new sensor, and filling the tubing isn't a new site.
    @Test func fillsAndSensorSessionsAreChanges() {
        let changes = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: 77).equipmentChanges
        #expect(changes.map(\.kind) == [.cartridgeFilled, .cannulaFilled, .sensorStarted, .sensorJoined, .tubingFilled])
        #expect(changes.map(\.record) == [id(5), id(6), id(7), id(8), id(9)])
    }

    /// A BG the calculator took from the CGM is no fingerstick, one from a phone may be either, and one used to calibrate
    /// has a calibration record.
    @Test func fingersticksCalibrationsAndModesAreMarkers() {
        func raw(_ type: Int, _ sequence: UInt32, _ body: [UInt8]) -> [UInt8] {
            ScriptedPump.record(typeId: type, pumpTime: 999_000 + sequence, sequence: sequence, body: body)
        }
        func bg(
            _ sequence: UInt32, _ mgdl: UInt8, calibrates: UInt8 = 0, fromCGM: UInt8 = 0, fromPhone: UInt8 = 0
        ) -> [UInt8] {
            let zeros = [UInt8](repeating: 0, count: 9)
            return raw(BGHistoryLog.typeId, sequence, [mgdl, 0, calibrates, fromCGM] + zeros + [fromPhone, 0, 0])
        }
        func batch(_ records: [[UInt8]], pump: UInt32? = 77) -> PumpHistoryBatch {
            HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: pump)
        }
        let records = [
            bg(1, 110), bg(2, 120, fromCGM: 1), bg(3, 130, calibrates: 1),
            raw(CgmCalibrationG7HistoryLog.typeId, 4, [130, 0, 0, 0]),
            raw(CgmCalibrationGxHistoryLog.typeId, 5, [140, 0, 0, 0]), bg(6, 0),
            raw(ControlIQUserModeChangeHistoryLog.typeId, 7, [1, 0, 1]),
            raw(ControlIQUserModeChangeHistoryLog.typeId, 8, [2, 1, 3]),
            raw(ControlIQUserModeChangeHistoryLog.typeId, 9, [0, 2, 4]), bg(10, 150, fromPhone: 1),
            bg(11, 160, fromCGM: 1, fromPhone: 1)
        ]
        let markers = batch(records).markers
        #expect(
            markers.map(\.kind) == [
                .fingerstick, .calibration, .calibration, .sleep, .exercise, .normal, .phoneGlucose
            ])
        #expect(markers.map(\.mgdl) == [110, 130, 140, nil, nil, nil, 150])
        #expect(markers.map(\.record) == [id(1), id(4), id(5), id(7), id(8), id(9), id(10)])
        #expect(batch(records, pump: nil).markers.isEmpty)
    }

    @Test func alarmsAlertsAndClockChangesAreKept() {
        func le32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
        func raw(_ type: Int, _ sequence: UInt32, _ body: [UInt8]) -> [UInt8] {
            ScriptedPump.record(typeId: type, pumpTime: 999_000 + sequence, sequence: sequence, body: body)
        }
        let records = [
            raw(AlarmActivatedHistoryLog.typeId, 1, le32(2)), raw(AlarmClearedHistoryLog.typeId, 2, le32(2)),
            raw(AlertActivatedHistoryLog.typeId, 3, le32(0)), raw(AlertClearedHistoryLog.typeId, 4, le32(0)),
            raw(MalfunctionHistoryLog.typeId, 5, le32(9)), raw(AlarmAckHistoryLog.typeId, 6, le32(2)),
            raw(TimeChangedHistoryLog.typeId, 7, le32(7_200_000) + le32(3_600_000)),
            raw(DateChangeHistoryLog.typeId, 8, le32(6000) + le32(6001)),
            raw(AlertAckHistoryLog.typeId, 9, le32(0)),
            raw(CgmAlertActivatedDexHistoryLog.typeId, 10, [2]), raw(CgmAlertAckDexHistoryLog.typeId, 11, [2]),
            raw(CgmAlertClearedDexHistoryLog.typeId, 12, [2]),
            raw(ControlIQPcmChangeHistoryLog.typeId, 13, [3, 1]), raw(ControlIQPcmChangeHistoryLog.typeId, 14, [0, 9]),
            raw(ControlIQPcmChangeHistoryLog.typeId, 15, [9, 3])
        ]
        let batch = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: 77)
        let own = batch.notices.filter { $0.kind != .cgmAlert }, cgm = batch.notices.filter { $0.kind == .cgmAlert }
        #expect(own.map(\.kind) == [.alarm, .alarm, .alert, .alert, .malfunction, .alarm, .alert])
        #expect(own.prefix(5).map(\.name) == ["Occlusion", "Occlusion", "Low insulin", "Low insulin", nil])
        #expect(own.map(\.step) == [.raised, .cleared, .raised, .cleared, .raised, .acknowledged, .acknowledged])
        #expect(own.map(\.record) == [1, 2, 3, 4, 5, 6, 9].map(id))
        #expect(cgm.map(\.step) == [.raised, .acknowledged, .cleared] && cgm.allSatisfy { $0.number == 2 })
        #expect(cgm.first?.name?.isEmpty == false)
        let moves = batch.markers.filter { $0.kind == .clockSet }, control = batch.markers.filter { $0.control != nil }
        #expect(moves.map(\.movedBySeconds) == [-3600, 86_400])
        // A number Tandem doesn't name is no state.
        #expect(control.map(\.control) == [.closedLoop, PumpMarker.Control.none])
        #expect(control.map(\.previousControl) == [.openLoop, nil] && batch.markers.count == 4)
        #expect(HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime).notices.isEmpty)
    }

    @Test func reasonsRemindersModesAndChargingAreKept() {
        func raw(_ type: Int, _ sequence: UInt32, _ body: [UInt8]) -> [UInt8] {
            ScriptedPump.record(typeId: type, pumpTime: 999_000 + sequence, sequence: sequence, body: body)
        }
        func mode(_ sequence: UInt32, _ bytes: [Int: UInt8]) -> [UInt8] {
            raw(ControlIQUserModeChangeHistoryLog.typeId, sequence, (0..<16).map { bytes[$0] ?? 0 })
        }
        func suspended(_ sequence: UInt32, _ reason: UInt8) -> [UInt8] {
            raw(PumpingSuspendedHistoryLog.typeId, sequence, [0, 0, 0, 0, 0, 0, reason, 0])
        }
        func bolus(_ sequence: UInt32, _ status: Int) -> [UInt8] {
            raw(
                BolusCompletedHistoryLog.typeId, sequence,
                ScriptedPump.bolusCompletedBody(
                    bolusId: Int(sequence), completionStatus: status, iob: 0, delivered: 1, requested: 2))
        }
        let records = [
            suspended(1, 0), suspended(2, 1), suspended(3, 6), suspended(4, 9), bolus(5, 0), bolus(6, 3), bolus(7, 4),
            raw(ReminderActivatedHistoryLog.typeId, 8, [2, 0, 0, 0]),
            raw(ReminderSnoozedHistoryLog.typeId, 9, [2, 0, 0, 0]),
            raw(ReminderDismissedHistoryLog.typeId, 10, [40, 0, 0, 0]),
            // Asked for, on the pump's screen, by its schedule, and with a request that doesn't fit.
            mode(11, [0: 1, 2: 1]), mode(12, [0: 1, 4: 1]), mode(13, [0: 1, 5: 1]), mode(14, [0: 1, 2: 4]),
            mode(15, [0: 2, 2: 3, 9: 1, 10: 90]), mode(16, [0: 2, 2: 3, 10: 90]), mode(17, [1: 2]),
            raw(AaAutoBolusRejectedHistoryLog.typeId, 18, []), raw(ChargingStartedHistoryLog.typeId, 19, []),
            raw(ChargingStoppedHistoryLog.typeId, 20, [])
        ]
        let batch = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: 77)
        #expect(batch.deliveryChanges.map(\.stopReason) == [.user, .alarm, .predictedLow, nil])
        #expect(batch.bolusDetails.map(\.stopReason) == [.user, .phone] && batch.bolusDetails.map(\.bolusId) == [5, 7])
        #expect(batch.notices.map(\.step) == [.raised, .snoozed, .acknowledged])
        #expect(batch.notices.map(\.name) == ["Site change reminder", "Site change reminder", nil])
        #expect(batch.notices.allSatisfy { $0.kind == .reminder })
        #expect(batch.markers.map(\.bySchedule) == [false, false, true] + [Bool?](repeating: nil, count: 7))
        #expect(batch.markers.compactMap(\.plannedMinutes) == [90] && batch.markers[4].plannedMinutes == 90)
        #expect(batch.markers.suffix(3).map(\.kind) == [.autoBolusRejected, .chargingStarted, .chargingStopped])
    }

    @Test func withNoSerialNothingIsNamed() {
        let batch = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime)
        #expect(batch.boluses.count == 1 && batch.boluses.first?.record == nil)
        #expect(batch.equipmentChanges.isEmpty)
    }

    @Test func aSyncFilesRecordsUnderThePairedPumpsSerial() async {
        let rig = Rig(configure: {
            $0.unsupportedReads = []
            _ = $0.appendHistory(typeId: PumpingSuspendedHistoryLog.typeId, at: $0.wallClockAtStart - 1800, body: [])
        })
        await rig.startHeld()
        let session = rig.session
        let sync = Task { await session.syncHistory() }
        await rig.run(for: 6)
        await rig.value(of: sync)
        let serial = await session.pairing?.trustedSerial
        let kept = await rig.sink.batches.flatMap(\.deliveryChanges)
        #expect(serial != nil && kept.count == 1)
        #expect(kept.first?.record?.pump == serial)
    }
}
