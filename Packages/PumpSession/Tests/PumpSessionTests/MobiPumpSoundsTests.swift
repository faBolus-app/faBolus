import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump's sounds and snooze set from the phone, on a pump with no screen: the snooze first, then the sounds,
/// each only when it changed, the pump's answer and the reads after it deciding how it went, none while a bolus is
/// followed or another save is out, and all three read again after a save and returned with it. A t:slim is sent
/// none.
@MainActor
@Suite struct MobiPumpSoundsTests {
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
        await session.readPumpSounds()
        await rig.settle()
    }

    /// The control writes the pump took, in order.
    func writes(_ rig: Rig) -> [UInt8] {
        let control = MessageKey(SetPumpSoundsRequest.self).characteristic
        let ops = [SetPumpAlertSnoozeRequest.props.opCode, SetPumpSoundsRequest.props.opCode]
        return rig.pump.arrivals.filter { $0.characteristic == control && ops.contains($0.opCode) }.map(\.opCode)
    }

    /// The sounds come from PumpGlobals, the CGM sound from CGMHardwareInfo's byte 16, and the snooze from its own
    /// read.
    @Test func theSoundsAndSnoozeAreRead() async {
        let rig = await heldRig {
            $0.sounds.reminders = 3
            $0.sounds.alarms = 3
            $0.cgmSound = 3
            $0.snooze = (enabled: true, minutes: 20)
        }
        await read(rig)
        let state = await rig.session.state
        #expect(state.pumpSounds?.value == PumpSounds(quickBolus: 0, bolus: 0, reminders: 3, alerts: 0, alarms: 3))
        #expect(state.cgmAlertSound?.value == .repeatingLows)
        #expect(state.alertSnooze?.value == PumpAlertSnooze(enabled: true, minutes: 20))
        // The transmitter string is still read from the same reply.
        #expect(state.cgmHardwareInfo?.value == "8KX21P")
    }

    /// The snooze goes first as on and minutes; then the sounds, the button and fill tubing as the unknown option with
    /// their bits clear, and the changed bit for the alarms. All three are read back, as the pump holds them.
    @Test func theSnoozeThenTheSoundsAreSentAndReadBack() async {
        let rig = await heldRig()
        await read(rig)
        let state = await rig.session.state
        guard let current = state.pumpSounds?.value,
            let snooze = PumpSnoozeChange(minutes: 30, current: state.alertSnooze?.value)
        else {
            Issue.record("not read")
            return
        }
        var chosen = current
        chosen.alarms = PumpSoundOption.vibrate.rawValue
        guard
            let sounds = PumpSoundsChange(
                sounds: chosen, cgm: .normal, current: current, currentCGM: state.cgmAlertSound?.value)
        else {
            Issue.record("no change")
            return
        }
        let before = rig.pump.arrivals(of: PumpGlobalsRequest.self).count
        let session = rig.session
        let save = await rig.run(upTo: 60) { await session.savePumpSounds(snooze: snooze, sounds: sounds) }
        #expect(save?.snooze == .accepted && save?.sounds == .accepted)
        let unoffered = UInt8(PumpSoundRules.unofferedSound)
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).map(\.cargo) == [[1, 30]])
        #expect(
            rig.pump.arrivals(of: SetPumpSoundsRequest.self).map(\.cargo)
                == [[unoffered, 0, 0, 0, 0, 3, unoffered, 2, 0x20]])
        #expect(writes(rig) == [SetPumpAlertSnoozeRequest.props.opCode, SetPumpSoundsRequest.props.opCode])
        #expect(rig.pump.arrivals(of: PumpGlobalsRequest.self).count > before)
        // The reads after come back with the save, as the pump holds them.
        #expect(
            save?.after
                == PumpSoundsReport(
                    snooze: PumpAlertSnooze(enabled: true, minutes: 30),
                    sounds: PumpSounds(quickBolus: 0, bolus: 0, reminders: 0, alerts: 0, alarms: 3), cgm: .normal))
        await rig.settle()
        let after = await rig.session.state
        #expect(after.pumpSounds?.value.alarms == 3)
        #expect(after.alertSnooze?.value == PumpAlertSnooze(enabled: true, minutes: 30))
    }

    /// The CGM sound marks bit 7, and off for the snooze goes as off with no minutes.
    @Test func theCGMSoundMarksBitSevenAndTheSnoozeGoesOff() async {
        let rig = await heldRig { $0.snooze = (enabled: true, minutes: 10) }
        await read(rig)
        let state = await rig.session.state
        guard let current = state.pumpSounds?.value,
            let snooze = PumpSnoozeChange(minutes: 0, current: state.alertSnooze?.value),
            let sounds = PumpSoundsChange(
                sounds: current, cgm: .vibrate, current: current, currentCGM: state.cgmAlertSound?.value)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        let save = await rig.run(upTo: 60) { await session.savePumpSounds(snooze: snooze, sounds: sounds) }
        #expect(save?.snooze == .accepted && save?.sounds == .accepted)
        #expect(save?.after?.cgm == .vibrate && save?.after?.snooze?.shownMinutes == 0)
        let unoffered = UInt8(PumpSoundRules.unofferedSound)
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).map(\.cargo) == [[0, 0]])
        #expect(
            rig.pump.arrivals(of: SetPumpSoundsRequest.self).map(\.cargo)
                == [[unoffered, 0, 0, 0, 0, 0, unoffered, 0, 0x80]])
        await rig.settle()
        #expect(await rig.session.state.cgmAlertSound?.value == .vibrate)
        #expect(rig.pump.sounds.button == 0 && rig.pump.sounds.fillTubing == 0, "the unmarked sounds are kept")
    }

    /// Only what changed is sent: the sounds alone, with no snooze write.
    @Test func theSoundsAloneSendNoSnooze() async {
        let rig = await heldRig()
        await read(rig)
        let state = await rig.session.state
        guard let current = state.pumpSounds?.value else { return }
        var chosen = current
        chosen.bolus = 3
        guard
            let sounds = PumpSoundsChange(
                sounds: chosen, cgm: .normal, current: current, currentCGM: state.cgmAlertSound?.value)
        else { return }
        let session = rig.session
        let save = await rig.run(upTo: 60) { await session.savePumpSounds(snooze: nil, sounds: sounds) }
        #expect(save?.snooze == nil && save?.sounds == .accepted)
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
    }

    /// The pump alerts' volume goes in the alerts' byte with only their bit marked, and is read back.
    @Test func aQuieterAlertBeepIsSentAndReadBack() async {
        let rig = await heldRig()
        await read(rig)
        let state = await rig.session.state
        guard let current = state.pumpSounds?.value else {
            Issue.record("not read")
            return
        }
        var chosen = current
        chosen.alerts = PumpSoundOption.lowBeep.rawValue
        guard
            let sounds = PumpSoundsChange(
                sounds: chosen, cgm: .normal, current: current, currentCGM: state.cgmAlertSound?.value)
        else {
            Issue.record("no change")
            return
        }
        let session = rig.session
        let save = await rig.run(upTo: 60) { await session.savePumpSounds(snooze: nil, sounds: sounds) }
        #expect(save?.sounds == .accepted && save?.after?.sounds?.alerts == 2)
        let unoffered = UInt8(PumpSoundRules.unofferedSound)
        #expect(
            rig.pump.arrivals(of: SetPumpSoundsRequest.self).map(\.cargo)
                == [[unoffered, 0, 0, 0, 2, 0, unoffered, 2, 0x10]])
    }

    /// A refused snooze stops the save: the sounds aren't sent, and all three are still read again and returned.
    @Test func aRefusedSnoozeSendsNoSounds() async {
        let rig = await heldRig { $0.snoozeWriteStatus = 1 }
        await read(rig)
        let state = await rig.session.state
        guard let current = state.pumpSounds?.value,
            let snooze = PumpSnoozeChange(minutes: 20, current: state.alertSnooze?.value),
            let sounds = PumpSoundsChange(
                sounds: current, cgm: .vibrate, current: current, currentCGM: state.cgmAlertSound?.value)
        else { return }
        let before = rig.pump.arrivals(of: SnoozeSettingsRequest.self).count
        let session = rig.session
        let save = await rig.run(upTo: 60) { await session.savePumpSounds(snooze: snooze, sounds: sounds) }
        #expect(save?.snooze == .refused && save?.sounds == .notSent)
        #expect(save?.after?.snooze == PumpAlertSnooze(enabled: false, minutes: 10))
        #expect(rig.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SnoozeSettingsRequest.self).count > before)
    }

    /// A refused sounds write after a taken snooze says so; the pump keeps its sounds.
    @Test func refusedSoundsAfterATakenSnooze() async {
        let rig = await heldRig { $0.soundsWriteStatus = 1 }
        await read(rig)
        let state = await rig.session.state
        guard let current = state.pumpSounds?.value,
            let snooze = PumpSnoozeChange(minutes: 20, current: state.alertSnooze?.value),
            let sounds = PumpSoundsChange(
                sounds: current, cgm: .vibrate, current: current, currentCGM: state.cgmAlertSound?.value)
        else { return }
        let session = rig.session
        let save = await rig.run(upTo: 60) { await session.savePumpSounds(snooze: snooze, sounds: sounds) }
        #expect(save?.snooze == .accepted && save?.sounds == .refused)
        #expect(save?.after?.cgm == .normal)
        #expect(rig.pump.cgmSound == 2)
    }

    /// No answer leaves it unconfirmed, never saved.
    @Test func noAnswerIsUnconfirmed() async {
        let rig = await heldRig { $0.answers[MessageKey(SetPumpAlertSnoozeRequest.self)] = .silent }
        guard let snooze = PumpSnoozeChange(minutes: 30, current: nil) else { return }
        let session = rig.session
        let save = await rig.run(upTo: 150, step: 1) { await session.savePumpSounds(snooze: snooze, sounds: nil) }
        #expect(save?.snooze == .unconfirmed && save?.sounds == nil)
    }

    /// A status-0 reply whose read back fails is unconfirmed, never saved.
    @Test func aFailedReadBackIsUnconfirmed() async {
        let rig = await heldRig { $0.answers[MessageKey(SnoozeSettingsRequest.self)] = .error(code: 0, drops: false) }
        guard let snooze = PumpSnoozeChange(minutes: 30, current: nil) else { return }
        let session = rig.session
        // The connection's own snooze read gets the same answer, which holds the link until its deadline: a save asked
        // for meanwhile would wait too long and not be sent.
        await rig.run(for: 70, step: 1)
        let save = await rig.run(upTo: 300) { await session.savePumpSounds(snooze: snooze, sounds: nil) }
        #expect(save?.snooze == .unconfirmed && save?.after?.snooze == nil)
        #expect(rig.pump.snooze.enabled && rig.pump.snooze.minutes == 30, "the pump took it")
    }

    /// Nothing is sent while a bolus is followed, as the pump's other alert writes aren't.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig { $0.unsupportedReads = [] }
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
        guard let snooze = PumpSnoozeChange(minutes: 30, current: nil) else { return }
        let session = rig.session
        let save = await rig.run(upTo: 30) { await session.savePumpSounds(snooze: snooze, sounds: nil) }
        #expect(save == PumpSoundsSave(snooze: .notSent, sounds: nil))
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
    }

    /// While a dose is being prepared nothing is sent or read for a save: it is refused up front, before its clock
    /// read, and says it wasn't sent.
    @Test func nothingIsSentWhileADoseIsPrepared() async {
        let rig = await heldRig()
        let session = rig.session
        rig.pump.answers[MessageKey(BolusCalcDataSnapshotRequest.self)] = .silent
        let preparing = Task { await session.prepareDose() }
        await rig.run(for: 1)
        guard let snooze = PumpSnoozeChange(minutes: 30, current: nil) else { return }
        let clockReads = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        let save = await rig.run(upTo: 30) { await session.savePumpSounds(snooze: snooze, sounds: nil) }
        #expect(save == PumpSoundsSave(snooze: .notSent, sounds: nil))
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clockReads)
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        rig.pump.answers[MessageKey(BolusCalcDataSnapshotRequest.self)] = nil
        _ = await rig.run(upTo: 300) { await preparing.value }
    }

    /// A second save isn't sent while one is out with its reads after.
    @Test func aSecondSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        guard let first = PumpSnoozeChange(minutes: 20, current: nil),
            let second = PumpSnoozeChange(minutes: 30, current: nil)
        else { return }
        let session = rig.session
        let results = await rig.run(upTo: 90) {
            async let a = session.savePumpSounds(snooze: first, sounds: nil)
            async let b = session.savePumpSounds(snooze: second, sounds: nil)
            return await [a.snooze, b.snooze]
        }
        #expect(results?.contains(.accepted) == true && results?.contains(.notSent) == true)
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).count == 1)
    }

    /// A t:slim's sounds are on its own screen: faBolus sends it none, and reads none.
    @Test func aTslimIsSentNone() async {
        let rig = await heldRig(.tslim)
        await read(rig)
        let session = rig.session
        let snooze = PumpSnoozeChange(minutes: 30, current: nil)
        let save = await rig.run(upTo: 30) { await session.savePumpSounds(snooze: snooze, sounds: nil) }
        #expect(save == PumpSoundsSave(snooze: .notSent, sounds: nil))
        #expect(await rig.session.state.pumpSounds == nil)
        #expect(await rig.session.state.cgmAlertSound == nil)
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty)
    }
}
