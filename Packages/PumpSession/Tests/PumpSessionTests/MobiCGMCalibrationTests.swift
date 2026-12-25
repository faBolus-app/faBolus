import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A Mobi's CGM calibrated from the phone: the BG entry a bolus sends, with its calibrate flag on and no bolus
/// named, only in a session it is offered in, taken on a status-0 reply, and the CGM status read again after. A
/// t:slim is sent none.
@MainActor
@Suite struct MobiCGMCalibrationTests {
    /// A session running for three days, its reads in.
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.cgmSessionState = 2
                $0.cgmSensorType = 3
                $0.cgmSensorStartedAt = $0.wallClockAtStart &- 3 * 86_400
                configure($0)
            })
        await rig.startHeld()
        await rig.run(for: 20, step: 2)
        return rig
    }

    func calibrate(_ rig: Rig, _ mgdl: Int) async -> CGMCalibrationWrite? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.calibrateCGM(mgdl: mgdl) }
    }

    /// The entry carries the fingerstick, the calibrate flag, a manual entry, the named source and no bolus, and the
    /// pump's last calibration comes back from the CGM status read after it.
    @Test func aCalibrationIsSentWithItsFlagAndReadBack() async throws {
        let rig = await heldRig()
        let before = rig.pump.arrivals(of: CgmStatusV2Request.self).count
        let write = await calibrate(rig, 125)
        #expect(write?.outcome == .accepted)
        #expect(write?.after?.lastCalibration != nil)
        #expect(rig.pump.calibrations == [125])
        let entry = try #require(rig.pump.bgEntries.last)
        #expect(Array(entry.prefix(5)) == [125, 0, 1, 0, UInt8(BolusCommands.calibrationSourceId)])
        #expect(Array(entry.suffix(2)) == [0, 0])
        #expect(rig.pump.arrivals(of: CgmStatusV2Request.self).count > before)
    }

    /// From status B, a start still pending is a sensor warming up, whatever start time and reading the pump still
    /// holds from the last one: nothing is sent.
    @Test func aPendingStartSendsNothingFromStatusB() async {
        let rig = await heldRig { $0.cgmSessionState = 1 }
        #expect(await calibrate(rig, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.bgEntries.isEmpty)
    }

    /// The session is read again just before the write: one that ended since the last read gets nothing.
    @Test func aSessionEndedSinceTheLastReadGetsNothing() async {
        let rig = await heldRig()
        #expect(await rig.session.state.cgmSessionRunning?.value == true)
        rig.pump.cgmSessionState = 0
        #expect(await calibrate(rig, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.bgEntries.isEmpty)
        #expect(await rig.session.state.cgmSessionRunning?.value == false)
    }

    /// One waiting its turn as a dose begins to be prepared is withdrawn, and never goes after it.
    @Test func aDosePreparedWhileOneWaitsWithdrawsIt() async {
        let rig = await heldRig()
        let session = rig.session
        let clocks = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.late(seconds: 5)]
        let write = Task { await session.calibrateCGM(mgdl: 140) }
        #expect(await rig.until { rig.pump.arrivals(of: TimeSinceResetRequest.self).count > clocks })
        await session.setPreparingDose(1)
        await rig.run(for: 10)
        #expect(await rig.value(of: write) == CGMCalibrationWrite(outcome: .notSent))
        await session.setPreparingDose(0)
        await rig.run(for: 60, step: 1)
        #expect(rig.pump.bgEntries.isEmpty)
    }

    /// No session running, a stop pending, or a state faBolus doesn't know: nothing is sent.
    @Test(arguments: [UInt8(0), 3, 9])
    func notWithoutASessionRunning(_ state: UInt8) async {
        let rig = await heldRig { $0.cgmSessionState = state }
        #expect(await calibrate(rig, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.bgEntries.isEmpty)
    }

    /// From status B, a sensor with no reading since it started is still warming up: nothing is sent.
    @Test func notWhileWarmingUpWithNoReading() async {
        let rig = await heldRig {
            $0.glucose = nil
            $0.cgmSensorStartedAt = $0.wallClockAtStart
        }
        #expect(await calibrate(rig, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.bgEntries.isEmpty)
    }

    /// From status C, the warm-up's time left decides: some left sends nothing, none left sends it, even with a
    /// reading since the sensor started (which is all status B goes by).
    @Test func statusCsWarmUpDecides() async {
        // A G7 Mobi with dynamic warm-up reads status C once its feature sets have been read, from its next
        // routine CGM status read; until then the session holds what status B said at connection.
        func readingStatusC(warmUpLeft: Int) async -> Rig {
            let rig = await heldRig {
                $0.dynamicCGMWarmUp = true
                $0.cgmSensorType = 3
                $0.cgmWarmUpSecondsLeft = warmUpLeft
            }
            for _ in 0..<30 where rig.pump.arrivals(of: CGMStatusCRequest.self).isEmpty {
                await rig.run(for: 60, step: 10)
            }
            #expect(await rig.session.state.capabilities.cgmStatusForm == .c)
            #expect(!rig.pump.arrivals(of: CGMStatusCRequest.self).isEmpty)
            return rig
        }
        let warming = await readingStatusC(warmUpLeft: 1200)
        #expect(await warming.session.state.cgmSession?.value.warmUpSecondsRemaining == 1200)
        #expect(await calibrate(warming, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(warming.pump.bgEntries.isEmpty)
        let warm = await readingStatusC(warmUpLeft: 0)
        #expect(await calibrate(warm, 140)?.outcome == .accepted)
    }

    /// A refused status is a refusal, and the sensor took nothing; the read after still comes back.
    @Test func aRefusedStatusIsRefused() async {
        let rig = await heldRig { $0.calibrationStatus = 1 }
        let write = await calibrate(rig, 140)
        #expect(write?.outcome == .refused)
        #expect(write?.after != nil)
        #expect(rig.pump.calibrations.isEmpty)
    }

    /// A fingerstick outside the range a typed BG takes is never sent.
    @Test(arguments: [CalculatorGlucose.minimum - 1, CalculatorGlucose.maximum + 1])
    func aBGOutsideTheRangeIsntSent(_ mgdl: Int) async {
        let rig = await heldRig()
        #expect(await calibrate(rig, mgdl) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.bgEntries.isEmpty)
    }

    /// Nothing is sent while a bolus is followed: a calibration shifts the readings a dose is sized from.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig()
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        guard case .started = await rig.session.deliver(dose) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await calibrate(rig, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.calibrations.isEmpty)
    }

    /// A second calibration isn't sent while one is out with its read after.
    @Test func aSecondWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let results = await rig.run(upTo: 60) {
            async let a = session.calibrateCGM(mgdl: 130)
            async let b = session.calibrateCGM(mgdl: 150)
            return await [a.outcome, b.outcome]
        }
        #expect(results?.contains(.accepted) == true && results?.contains(.notSent) == true)
        #expect(rig.pump.calibrations.count == 1)
    }

    /// The BG entry before a bolus keeps its calibrate flag off and its remote source: the calibration reuses it
    /// and changes only what a calibration needs.
    @Test func theBolusEntryIsUnchanged() throws {
        let entry = try #require(BolusCommands.bgEntry(mgdl: 180, uptime: 7, bolusId: 12, calibrating: false))
        #expect(!entry.useForCgmCalibration && entry.sourceId == 1 && entry.bolusId == 12)
        #expect(entry.operationRisk == .benign)
        let calibration = try #require(PumpSession.calibrationRequest(mgdl: 180, uptime: 7))
        #expect(calibration.useForCgmCalibration && calibration.bolusId == 0 && calibration.entryTypeId == 0)
        #expect(calibration.operationRisk == .settings)
    }

    /// A t:slim's CGM is calibrated on the pump: faBolus sends it none.
    @Test func aTslimIsSentNone() async {
        let rig = await heldRig(.tslim)
        #expect(await calibrate(rig, 140) == CGMCalibrationWrite(outcome: .notSent))
        #expect(rig.pump.bgEntries.isEmpty)
    }
}
