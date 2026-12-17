import Foundation
import TandemMessages
import Testing
@testable import faBolusCore

@testable import PumpSession

/// The bolus messages are byte-for-byte what Tandem's own app sent for the same bolus, so the pump's
/// records read as they would for a bolus from Tandem's app.
@Suite struct BolusCommandsTests {
    private func make(
        _ units: Double, bolusId: Int, carbs: Double? = nil, bg: Int? = nil, iob: Double? = nil,
        carbUnits: Double? = nil, origin: DoseRequest.Origin = .phone, uptime: UInt32 = 0
    ) throws -> BolusCommands {
        try BolusCommands.make(
            composed(units, origin: origin, carbs: carbs, bg: bg, iob: iob, carbUnits: carbUnits), bolusId: bolusId,
            uptime: uptime)
    }

    @Test func aDoseTypedInUnitsMatchesTandemsCapture() throws {
        let c = try make(1.0, bolusId: 10650)
        #expect(c.initiate.cargo == TandemAppRequests.initiate10650)
        #expect(c.bgEntry == nil)
        #expect(c.carbEntry == nil)
    }

    @Test func aCarbOnlyDoseMatchesTandemsCapture() throws {
        let c = try make(0.13, bolusId: 10652, carbs: 13, bg: 142, iob: 0, carbUnits: 0.13)
        #expect(c.initiate.cargo == TandemAppRequests.initiate10652)
        let iob = try make(0.11, bolusId: 10653, carbs: 11, bg: 161, iob: 0.13, carbUnits: 0.11)
        #expect(iob.initiate.cargo == TandemAppRequests.initiate10653)
    }

    /// Carbs with a correction on top: type bits 3, the dose split into the carbs' part and the rest.
    @Test func aCarbDoseWithACorrectionIsSplitAsTandemsAppSplitsIt() throws {
        let a = try make(0.77, bolusId: 10677, carbs: 5, bg: 185, iob: 0, carbUnits: 0.05)
        #expect(a.initiate.cargo == TandemAppRequests.initiate10677)
        let b = try make(0.76, bolusId: 10678, carbs: 3, bg: 186, iob: 0, carbUnits: 0.03)
        #expect(b.initiate.cargo == TandemAppRequests.initiate10678)
    }

    /// The glucose a dose corrected from goes with it from 20 to 600 mg/dL, the calculator's range; one
    /// outside it isn't sent.
    @Test(arguments: [(20, 20), (600, 600), (19, 0), (601, 0)])
    func theCorrectionGlucoseGoesFrom20To600(bg: Int, sent: Int) throws {
        let c = try make(0.77, bolusId: 10677, carbs: 5, bg: bg, iob: 0, carbUnits: 0.05)
        #expect(c.initiate.bolusBG == sent)
        #expect(c.bgEntry?.bg == (sent > 0 ? sent : nil))
    }

    @Test func theEntriesCarryThePumpsSecondsSinceBootAsTandemsAppSends() throws {
        let c = try make(
            0.77, bolusId: 10677, carbs: 5, bg: 185, iob: 0, carbUnits: 0.05, uptime: TandemAppRequests.uptime10677)
        #expect(c.carbEntry?.cargo == TandemAppRequests.carbEntry10677)
        #expect(c.bgEntry?.cargo == TandemAppRequests.bgEntry10677)
    }

    /// A dose the user changed from the calculator's has no carb part, so it is all food (the proven
    /// form), never a guessed split.
    @Test func aChangedCarbDoseIsAllFood() throws {
        let c = try make(1.2, bolusId: 9, carbs: 10, bg: 180, iob: 0.4, carbUnits: nil)
        #expect(c.initiate.bolusTypeBitmask == InitiateBolusRequest.bitFood1)
        #expect(c.initiate.foodVolume == 1200)
        #expect(c.initiate.correctionVolume == 0)
    }

    /// Below target the dose is under the carbs' part: all food, never more food than the dose.
    @Test func aDoseUnderTheCarbsPartIsAllFood() throws {
        let c = try make(0.8, bolusId: 9, carbs: 10, bg: 90, iob: 0, carbUnits: 0.8)
        #expect(c.initiate.bolusTypeBitmask == InitiateBolusRequest.bitFood1)
        #expect(c.initiate.foodVolume == 800)
        #expect(c.initiate.correctionVolume == 0)
    }

    /// 0 g from the phone and 0 g from a remote reach the pump identically.
    @Test func zeroCarbsMapsTheSameFromEverySurface() throws {
        let phone = try make(1.25, bolusId: 9, carbs: 0, bg: 200, iob: 0.5)
        let remote = try make(
            1.25, bolusId: 9, carbs: 0, bg: 200, iob: 0.5,
            origin: .remote(peerId: "garmin", sentAt: Date(timeIntervalSince1970: 0)))
        #expect(phone.initiate.cargo == remote.initiate.cargo)
        #expect(phone.initiate.bolusTypeBitmask == InitiateBolusRequest.bitFood2)
        #expect(phone.initiate.foodVolume == 0)
        #expect(phone.carbEntry == nil)
        let units = try make(1.25, bolusId: 9, carbs: nil, bg: 200, iob: 0.5)
        #expect(units.initiate.bolusTypeBitmask == phone.initiate.bolusTypeBitmask)
    }

    /// The largest carbs and BG faBolus lets through, on the pump's largest bolus ID, still build both entries:
    /// TandemKit refuses an entry whose value doesn't fit its field (from 0.23.0), and the bolus would be refused
    /// with it, so these bounds must stay inside the entries' 16-bit fields.
    @Test func theLargestCarbsAndBGStillBuildTheirEntries() throws {
        let c = try make(
            1, bolusId: 0xFFFF, carbs: Double(BolusCommands.maxCarbGrams), bg: CalculatorGlucose.maximum, iob: 0)
        #expect(c.carbEntry?.carbs == BolusCommands.maxCarbGrams)
        #expect(c.bgEntry?.bg == CalculatorGlucose.maximum)
        #expect(c.carbEntry?.bolusId == 0xFFFF && c.bgEntry?.bolusId == 0xFFFF)
    }

    @Test func aDoseThePumpCantBeToldIsRefused() {
        #expect(throws: BolusCommands.Refusal.carbsOutOfRange) { try make(1, bolusId: 1, carbs: 1500) }
        #expect(throws: BolusCommands.Refusal.invalidAmount) { try make(.nan, bolusId: 1) }
        #expect(throws: BolusCommands.Refusal.invalidAmount) { try make(0, bolusId: 1) }
        // An extended bolus is built (the session's capability gate keeps it off a t:slim), but not one whose
        // later part or duration the pump can't be told.
        for (later, duration) in [(1.0, 0.0), (0, 3600), (1, 3600.5), (.nan, 3600)] {
            #expect(throws: BolusCommands.Refusal.invalidExtended) {
                try BolusCommands.make(extendedDose(now: 1, later: later, duration: duration), bolusId: 1, uptime: 0)
            }
        }
    }

    /// Tandem's Mobi app's extended bolus: the now part is the total volume, the later part the extended
    /// volume over its duration in seconds, with the extended bit. With no carbs, type bits 12 and no food or
    /// correction volume, as both captured extended boluses carry.
    @Test func anExtendedBolusIsBuiltAsTandemsMobiAppBuildsIt() throws {
        // The 2024-03-28 capture's cargo, from its frames (pumpX2 `testInitiateBolusRequest_Mobi_Extended`).
        let captured = hex(
            "fa000000" + "f501" + "0000" + "0c" + "00000000" + "00000000" + "0000" + "aa00" + "fa0a0000" + "fa000000"
                + "201c0000" + "00000000")
        let halfNow = try BolusCommands.make(
            extendedDose(now: 0.25, later: 0.25, duration: 7200, bg: 170, iob: 2.81), bolusId: 501, uptime: 0)
        #expect(halfNow.initiate.cargo == captured)
        #expect(halfNow.initiate.totalVolume == 250)
        #expect(halfNow.initiate.extendedVolume == 250)
        #expect(halfNow.initiate.extendedSeconds == 7200)
        #expect(halfNow.initiate.bolusTypeBitmask == 12)
        #expect(halfNow.initiate.foodVolume == 0 && halfNow.initiate.correctionVolume == 0)

        let allLater = try BolusCommands.make(extendedDose(now: 0, later: 2, duration: 28800), bolusId: 248, uptime: 0)
        #expect(allLater.initiate.totalVolume == 0)
        #expect(allLater.initiate.extendedVolume == 2000)
        #expect(allLater.initiate.extendedSeconds == 28800)
        #expect(allLater.initiate.bolusTypeBitmask == 12)

        // With carbs, the food and the correction split the whole dose, now and later together.
        let carbs = try BolusCommands.make(
            extendedDose(now: 1.5, later: 1, duration: 3600, carbs: 30, carbUnits: 2), bolusId: 7, uptime: 0)
        #expect(carbs.initiate.bolusTypeBitmask == 1 | 2 | 4)
        #expect(carbs.initiate.foodVolume == 2000)
        #expect(carbs.initiate.correctionVolume == 500)
        #expect(carbs.initiate.totalVolume == 1500)
        #expect(carbs.initiate.extendedVolume == 1000)
    }

    private func extendedDose(
        now: Double, later: Double, duration: TimeInterval, carbs: Double? = nil, carbUnits: Double? = nil,
        bg: Int? = nil, iob: Double? = nil
    ) -> ComposedDose {
        ComposedDose(
            request: DoseRequest(
                id: "x", origin: .phone, shape: .extended(nowUnits: now, laterUnits: later, duration: duration),
                carbsGrams: carbs, bgMgdl: bg),
            calculatorIOBUnits: iob, correctionGlucoseMgdl: bg, calculatorCarbUnits: carbUnits,
            usedIncludedStaleGlucose: false, notices: [])
    }

    private func hex(_ s: String) -> [UInt8] {
        stride(from: 0, to: s.count, by: 2).map {
            let i = s.index(s.startIndex, offsetBy: $0)
            return UInt8(s[i..<s.index(i, offsetBy: 2)], radix: 16)!
        }
    }
}
