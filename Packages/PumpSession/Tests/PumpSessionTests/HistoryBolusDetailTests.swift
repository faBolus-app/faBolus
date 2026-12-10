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
        #expect(merged == BolusDetail(bolusId: 13, automatic: false, carbGrams: 45, extended: false))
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
