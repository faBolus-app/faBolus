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

    /// A BG the calculator took from the CGM is no fingerstick, and one used to calibrate has a calibration record.
    @Test func fingersticksCalibrationsAndModesAreMarkers() {
        func raw(_ type: Int, _ sequence: UInt32, _ body: [UInt8]) -> [UInt8] {
            ScriptedPump.record(typeId: type, pumpTime: 999_000 + sequence, sequence: sequence, body: body)
        }
        func bg(_ sequence: UInt32, _ mgdl: UInt8, calibrates: UInt8 = 0, fromCGM: UInt8 = 0) -> [UInt8] {
            raw(BGHistoryLog.typeId, sequence, [mgdl, 0, calibrates, fromCGM] + [UInt8](repeating: 0, count: 12))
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
            raw(ControlIQUserModeChangeHistoryLog.typeId, 9, [0, 2, 4])
        ]
        let markers = batch(records).markers
        #expect(markers.map(\.kind) == [.fingerstick, .calibration, .calibration, .sleep, .exercise, .normal])
        #expect(markers.map(\.mgdl) == [110, 130, 140, nil, nil, nil])
        #expect(markers.map(\.record) == [id(1), id(4), id(5), id(7), id(8), id(9)])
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
            raw(DateChangeHistoryLog.typeId, 8, le32(6000) + le32(6001))
        ]
        let batch = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime, pump: 77)
        #expect(batch.notices.map(\.kind) == [.alarm, .alarm, .alert, .alert, .malfunction])
        #expect(batch.notices.map(\.name) == ["Occlusion", "Occlusion", "Low insulin", "Low insulin", nil])
        #expect(batch.notices.map(\.raised) == [true, false, true, false, true])
        #expect(batch.notices.map(\.record) == (1...5).map(id))
        #expect(batch.markers.map(\.movedBySeconds) == [-3600, 86_400])
        #expect(batch.markers.map(\.kind) == [.clockSet, .clockSet])
        #expect(HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime).notices.isEmpty)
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
