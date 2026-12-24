import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump's CGM alerts set from the phone, on a pump with no screen: the bytes and the masks, the pump's answer
/// deciding how it went, and the setting read again after each write. A t:slim is sent none.
@MainActor
@Suite struct MobiPumpCGMAlertsTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func read(_ rig: Rig) async {
        let session = rig.session
        await session.readPumpCGMAlerts()
        await rig.settle()
    }

    /// All three settings are read, decoded as the pump gives them.
    @Test func theThreeSettingsAreRead() async {
        let rig = await heldRig {
            $0.cgmLowAlert = (enabled: true, mgdl: 70, repeatMinutes: 30)
            $0.cgmFallAlert = (enabled: true, rate: 2)
            $0.cgmOutOfRangeAlert = (enabled: false, minutes: 45)
        }
        await read(rig)
        let state = await rig.session.state
        let glucose = state.cgmGlucoseAlerts?.value
        #expect(glucose?.low == PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 70, repeatMinutes: 30))
        #expect(glucose?.high == PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 200, repeatMinutes: 0))
        #expect(state.cgmRateAlerts?.value.fall == PumpCGMRateAlert(enabled: true, mgdlPerMinute: 2))
        #expect(state.cgmRateAlerts?.value.rise == PumpCGMRateAlert(enabled: false, mgdlPerMinute: 3))
        #expect(state.cgmOutOfRangeAlert?.value == PumpCGMOutOfRangeAlert(enabled: false, minutes: 45))
    }

    /// The high alert sends its level and repeat as two little-endian u16s, type 0, on, and the mask of what
    /// changed; the pair is read back, as the pump holds it.
    @Test func theHighAlertIsSentAndReadBack() async {
        let rig = await heldRig()
        await read(rig)
        let current = await rig.session.state.cgmGlucoseAlerts?.value
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 60, current: current)
        else {
            Issue.record("no change")
            return
        }
        let before = rig.pump.arrivals(of: CGMGlucoseAlertSettingsRequest.self).count
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(change) } == .accepted)
        // 250 = 0xFA; the level and the repeat changed, so bits 1 and 2.
        #expect(rig.pump.arrivals(of: CgmHighLowAlertRequest.self).map(\.cargo) == [[0xFA, 0, 60, 0, 0, 1, 6]])
        await rig.settle()
        #expect(rig.pump.arrivals(of: CGMGlucoseAlertSettingsRequest.self).count > before)
        let high = await rig.session.state.cgmGlucoseAlerts?.value.high
        #expect(high == PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 250, repeatMinutes: 60))
    }

    /// With nothing read, the low alert marks all three fields, as type 1.
    @Test func theLowAlertWithNothingReadMarksEverything() async {
        let rig = await heldRig()
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: .low, enabled: true, thresholdMgdl: 70, repeatMinutes: 15, current: nil)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(change) } == .accepted)
        #expect(rig.pump.arrivals(of: CgmHighLowAlertRequest.self).map(\.cargo) == [[70, 0, 15, 0, 1, 1, 7]])
        let low = rig.pump.cgmLowAlert
        #expect(low.enabled && low.mgdl == 70 && low.repeatMinutes == 15)
    }

    /// A 90-minute repeat the pump holds is read as 90. A save of the level sends 90 back with the repeat bit
    /// clear, and the pump keeps it; picking an hour from it sends 60 with the repeat bit set.
    @Test func aHeldNinetyMinuteRepeatIsKeptOrChangedOnPurpose() async {
        let rig = await heldRig { $0.cgmHighAlert = (enabled: true, mgdl: 200, repeatMinutes: 90) }
        await read(rig)
        let session = rig.session
        let current = await session.state.cgmGlucoseAlerts?.value
        #expect(current?.high.repeatMinutes == 90)
        guard
            let level = PumpCGMGlucoseAlertChange(
                kind: .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 90, current: current)
        else {
            Issue.record("no change")
            return
        }
        #expect(await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(level) } == .accepted)
        // 250 = 0xFA, 90 = 0x5A; only bit 1, the level.
        #expect(rig.pump.arrivals(of: CgmHighLowAlertRequest.self).last?.cargo == [0xFA, 0, 0x5A, 0, 0, 1, 0x02])
        await rig.settle()
        let afterLevel = await session.state.cgmGlucoseAlerts?.value
        #expect(afterLevel?.high == PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: 250, repeatMinutes: 90))
        guard
            let anHour = PumpCGMGlucoseAlertChange(
                kind: .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 60, current: afterLevel)
        else {
            Issue.record("an hour from a held 90 is a change")
            return
        }
        #expect(await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(anHour) } == .accepted)
        #expect(rig.pump.arrivals(of: CgmHighLowAlertRequest.self).last?.cargo == [0xFA, 0, 60, 0, 0, 1, 0x04])
        #expect(rig.pump.cgmHighAlert.repeatMinutes == 60)
    }

    /// Picking an hour when the pump already holds an hour sends nothing for the repeat: its bit stays clear.
    @Test func anHourWhenThePumpHoldsAnHourIsNoRepeatChange() async {
        let rig = await heldRig { $0.cgmHighAlert = (enabled: true, mgdl: 200, repeatMinutes: 60) }
        await read(rig)
        let session = rig.session
        let current = await session.state.cgmGlucoseAlerts?.value
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: .high, enabled: false, thresholdMgdl: 200, repeatMinutes: 60, current: current)
        else {
            Issue.record("no change")
            return
        }
        #expect(await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(change) } == .accepted)
        #expect(rig.pump.arrivals(of: CgmHighLowAlertRequest.self).map(\.cargo) == [[200, 0, 60, 0, 0, 0, 0x01]])
    }

    /// The rise alert sends type 0, on, the rate, and its mask; the rates are read back.
    @Test func theRiseAlertIsSentAndReadBack() async {
        let rig = await heldRig()
        await read(rig)
        let current = await rig.session.state.cgmRateAlerts?.value
        guard let change = PumpCGMRateAlertChange(kind: .rise, enabled: true, mgdlPerMinute: 2, current: current)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveCGMRateAlert(change) } == .accepted)
        #expect(rig.pump.arrivals(of: CgmRiseFallAlertRequest.self).map(\.cargo) == [[0, 1, 2, 3]])
        await rig.settle()
        let rise = await rig.session.state.cgmRateAlerts?.value.rise
        #expect(rise == PumpCGMRateAlert(enabled: true, mgdlPerMinute: 2))
    }

    /// Turning the out-of-range alert off marks only bit 0; the pump keeps its wait.
    @Test func theOutOfRangeAlertIsTurnedOffAndReadBack() async {
        let rig = await heldRig()
        await read(rig)
        let current = await rig.session.state.cgmOutOfRangeAlert?.value
        guard let change = PumpCGMOutOfRangeChange(enabled: false, minutes: 20, current: current) else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveCGMOutOfRangeAlert(change) } == .accepted)
        #expect(rig.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).map(\.cargo) == [[0, 20, 1]])
        await rig.settle()
        let read = await rig.session.state.cgmOutOfRangeAlert?.value
        #expect(read == PumpCGMOutOfRangeAlert(enabled: false, minutes: 20))
    }

    /// A refusal is a refusal, the pump keeps what it had, and the setting is still read again.
    @Test func aRefusedAlertIsRefusedAndReadAgain() async {
        let rig = await heldRig { $0.alertWriteStatus = 1 }
        guard let change = PumpCGMOutOfRangeChange(enabled: true, minutes: 60, current: nil) else { return }
        let before = rig.pump.arrivals(of: CGMOORAlertSettingsRequest.self).count
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.saveCGMOutOfRangeAlert(change) } == .refused)
        #expect(rig.pump.cgmOutOfRangeAlert.enabled && rig.pump.cgmOutOfRangeAlert.minutes == 20)
        await rig.settle()
        #expect(rig.pump.arrivals(of: CGMOORAlertSettingsRequest.self).count > before)
    }

    /// An empty reply is never a save: TandemKit fails it closed, so it ends refused or unconfirmed.
    @Test func anEmptyReplyIsRefused() async {
        let rig = await heldRig { $0.answers[MessageKey(CgmHighLowAlertRequest.self)] = .cargo([]) }
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, current: nil)
        else { return }
        let session = rig.session
        let outcome = await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(change) }
        #expect(outcome == .refused || outcome == .unconfirmed)
    }

    /// A second CGM alert save while one is out isn't sent: each one's mask is worked out from the alerts read
    /// before it.
    @Test func aSecondSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        guard
            let first = PumpCGMGlucoseAlertChange(
                kind: .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, current: nil),
            let second = PumpCGMOutOfRangeChange(enabled: true, minutes: 45, current: nil)
        else { return }
        let session = rig.session
        let saves = await rig.run(upTo: 30) {
            async let one = session.saveCGMGlucoseAlert(first)
            async let two = session.saveCGMOutOfRangeAlert(second)
            return await [one, two]
        }
        #expect(saves?.filter { $0 == .notSent }.count == 1)
        let sent =
            rig.pump.arrivals(of: CgmHighLowAlertRequest.self).count
            + rig.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).count
        #expect(sent == 1)
    }

    func extendedBolus() -> ComposedDose {
        ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
    }

    /// While a bolus is followed, none of the three is sent.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig()
        guard case .started = await rig.session.deliver(extendedBolus()) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        let session = rig.session
        if let change = PumpCGMOutOfRangeChange(enabled: false, minutes: 20, current: nil) {
            #expect(await rig.run(upTo: 30) { await session.saveCGMOutOfRangeAlert(change) } == .notSent)
        }
        if let change = PumpCGMRateAlertChange(kind: .fall, enabled: true, mgdlPerMinute: 2, current: nil) {
            #expect(await rig.run(upTo: 30) { await session.saveCGMRateAlert(change) } == .notSent)
        }
        #expect(rig.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: CgmRiseFallAlertRequest.self).isEmpty)
    }

    /// No answer leaves it unconfirmed, never saved.
    @Test func noAnswerIsUnconfirmed() async {
        let rig = await heldRig { $0.answers[MessageKey(CgmRiseFallAlertRequest.self)] = .silent }
        guard let change = PumpCGMRateAlertChange(kind: .fall, enabled: true, mgdlPerMinute: 3, current: nil) else {
            return
        }
        let session = rig.session
        #expect(await rig.run(upTo: 150, step: 1) { await session.saveCGMRateAlert(change) } == .unconfirmed)
    }

    /// A t:slim's CGM alerts are on its own screen: faBolus sends it none, and reads none.
    @Test func aTslimIsSentNone() async {
        let rig = await heldRig(.tslim)
        await read(rig)
        let session = rig.session
        if let change = PumpCGMOutOfRangeChange(enabled: false, minutes: 20, current: nil) {
            #expect(await rig.run(upTo: 30) { await session.saveCGMOutOfRangeAlert(change) } == .notSent)
        }
        if let change = PumpCGMGlucoseAlertChange(
            kind: .high, enabled: true, thresholdMgdl: 250, repeatMinutes: 0, current: nil)
        {
            #expect(await rig.run(upTo: 30) { await session.saveCGMGlucoseAlert(change) } == .notSent)
        }
        #expect(await rig.session.state.cgmGlucoseAlerts == nil)
        #expect(rig.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: CgmHighLowAlertRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: CGMGlucoseAlertSettingsRequest.self).isEmpty)
    }

    /// While a dose is being prepared none goes, refused before the clock read a write starts with.
    @Test func nothingIsSentWhileADoseIsPrepared() async {
        let rig = await heldRig()
        let session = rig.session
        await session.setPreparingDose(1)
        let clocks = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        if let change = PumpCGMOutOfRangeChange(enabled: false, minutes: 20, current: nil) {
            #expect(await rig.run(upTo: 5) { await session.saveCGMOutOfRangeAlert(change) } == .notSent)
        }
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clocks)
        #expect(rig.pump.arrivals(of: CgmOutOfRangeAlertRequest.self).isEmpty)
    }
}
