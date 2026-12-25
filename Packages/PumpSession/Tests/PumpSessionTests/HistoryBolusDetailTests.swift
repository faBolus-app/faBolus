import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PumpSession

/// What the history says about each bolus beyond its amount (Control-IQ's own, carbs entered with it,
/// extended), gathered by bolus ID, and a profile edit the pump logged.
@MainActor
@Suite struct HistoryBolusDetailTests {
    let anchor = PumpClockAnchor(pumpTime: 1_000_000, phoneTime: Date(timeIntervalSince1970: 1_800_000_000))

    func delivery(id: Int, type: UInt8 = 0, source: UInt8, later: Int = 0, sequence: UInt32) -> [UInt8] {
        ScriptedPump.record(
            typeId: 280, pumpTime: 1_000_000 - 60, sequence: sequence,
            body: le16(id) + [0, type, source, 0] + le16(1000) + le16(later) + [UInt8](repeating: 0, count: 6))
    }

    func request(id: Int, carbs: Int, sequence: UInt32) -> [UInt8] {
        ScriptedPump.record(
            typeId: 64, pumpTime: 1_000_000 - 70, sequence: sequence, body: le16(id) + [0, 0] + le16(carbs))
    }

    func completed(id: Int, units: Float, sequence: UInt32) -> [UInt8] {
        ScriptedPump.record(
            typeId: 20, pumpTime: 1_000_000 - 10, sequence: sequence,
            body: ScriptedPump.bolusCompletedBody(
                bolusId: id, completionStatus: 3, iob: 0, delivered: units, requested: units))
    }

    @Test func aControlIQBolusIsMarkedAutomatic() {
        let batch = HistoryProjection.batch(
            [delivery(id: 12, source: 7, sequence: 1), completed(id: 12, units: 0.4, sequence: 2)], anchor: anchor,
            now: anchor.phoneTime)
        #expect(batch.bolusDetails == [BolusDetail(bolusId: 12, automatic: true, extended: false)])
        #expect(batch.boluses.map(\.bolusId) == [12])
    }

    @Test func theCarbsEnteredWithABolusComeFromItsRequest() {
        let batch = HistoryProjection.batch(
            [request(id: 13, carbs: 45, sequence: 1), delivery(id: 13, type: 16, source: 1, sequence: 2)],
            anchor: anchor, now: anchor.phoneTime)
        let merged = batch.bolusDetails.dropFirst().reduce(batch.bolusDetails[0]) { $0.merging($1) }
        #expect(merged.automatic == false && merged.carbGrams == 45 && merged.extended == false)
    }

    /// The three records of one request, in any order. The carb ratio is in thousandths.
    @Test func whatTheCalculatorHadComesFromTheThreeRequestRecords() {
        func float(_ value: Float) -> [UInt8] { withUnsafeBytes(of: value.bitPattern.littleEndian, Array.init) }
        func raw(_ type: Int, _ body: [UInt8]) -> [UInt8] {
            ScriptedPump.record(typeId: type, pumpTime: 1_000_000 - 70, sequence: UInt32(type), body: le16(13) + body)
        }
        let records = [
            raw(66, [0, 0] + float(5) + float(-0.5) + float(4.5)),
            raw(65, [0, 100, 0, 0, 0, 0] + le16(45) + le16(110) + [1, 0, 1, 0]),
            raw(64, [0, 1] + le16(45) + le16(182) + float(1.25) + le16(9000) + [0, 0])
        ]
        let details = HistoryProjection.batch(records, anchor: anchor, now: anchor.phoneTime).bolusDetails
        #expect(details.count == 3)
        let merged = details.dropFirst().reduce(details[0]) { $0.merging($1) }
        #expect(
            merged.calculation
                == BolusCalculation(
                    glucose: 182, insulinOnBoard: 1.25, carbRatio: 9, correctionFactor: 45, targetMgdl: 110,
                    foodUnits: 5, correctionUnits: -0.5, totalUnits: 4.5, overridden: true, correctionDeclined: false,
                    fromPhone: false))
        let phones = raw(64, [3, 0] + le16(0) + le16(0) + float(0) + le16(0) + [0, 0])
        let phone = HistoryProjection.batch([phones], anchor: anchor, now: anchor.phoneTime).bolusDetails.first
        #expect(phone?.calculation == BolusCalculation(insulinOnBoard: 0, fromPhone: true))
        // The second record's options say it too, whichever comes first.
        let entered = raw(64, [1, 0] + le16(0) + le16(0) + float(0) + le16(0) + [0, 0])
        let bluetooth = raw(65, [4, 100] + [UInt8](repeating: 0, count: 12))
        for pair in [[entered, bluetooth], [bluetooth, entered]] {
            let details = HistoryProjection.batch(pair, anchor: anchor, now: anchor.phoneTime).bolusDetails
            #expect(details.count == 2 && details[0].merging(details[1]).calculation?.fromPhone == true)
        }
    }

    @Test func aLaterPartMarksABolusExtended() {
        let batch = HistoryProjection.batch(
            [delivery(id: 14, type: 2, source: 1, later: 1500, sequence: 1)], anchor: anchor, now: anchor.phoneTime)
        #expect(batch.bolusDetails.first?.extended == true)
    }

    @Test func aProfileEditInTheLogIsReported() {
        let edit = ScriptedPump.record(typeId: 71, pumpTime: 1_000_000 - 120, sequence: 1, body: [2, 1, 0xFF])
        let batch = HistoryProjection.batch([edit], anchor: anchor, now: anchor.phoneTime)
        #expect(batch.profileEditedAt == anchor.phoneTime.addingTimeInterval(-120))
        #expect(!batch.isEmpty)
    }

    @Test func detailsMergeAcrossSyncsWithoutLosingWhatWasSaid() {
        let start = BolusDetail(bolusId: 9, carbGrams: 30)
        let later = BolusDetail(bolusId: 9, automatic: false, extended: false)
        #expect(start.merging(later) == BolusDetail(bolusId: 9, automatic: false, carbGrams: 30, extended: false))
        #expect(later.merging(BolusDetail(bolusId: 9, extended: true)).extended == true)
    }
}
