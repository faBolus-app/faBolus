import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump's sounds and snooze set from the phone, on a pump with no screen, as Tandem's Mobi app's Pump Sounds
/// screen sets them: the snooze first, then the sounds, each only when it changed, the pump's answer deciding how it
/// went, and all three read again after a save. A t:slim is sent none.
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
        #expect(save == PumpSoundsSave(snooze: .accepted, sounds: .accepted))
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).map(\.cargo) == [[1, 30]])
        #expect(rig.pump.arrivals(of: SetPumpSoundsRequest.self).map(\.cargo) == [[4, 0, 0, 0, 0, 3, 4, 2, 0x20]])
        #expect(writes(rig) == [SetPumpAlertSnoozeRequest.props.opCode, SetPumpSoundsRequest.props.opCode])
        await rig.settle()
        #expect(rig.pump.arrivals(of: PumpGlobalsRequest.self).count > before)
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
        #expect(save == PumpSoundsSave(snooze: .accepted, sounds: .accepted))
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).map(\.cargo) == [[0, 0]])
        #expect(rig.pump.arrivals(of: SetPumpSoundsRequest.self).map(\.cargo) == [[4, 0, 0, 0, 0, 0, 4, 0, 0x80]])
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
        #expect(save == PumpSoundsSave(snooze: nil, sounds: .accepted))
        #expect(rig.pump.arrivals(of: SetPumpAlertSnoozeRequest.self).isEmpty)
    }

    /// A refused snooze stops the save: the sounds aren't sent, and all three are still read again.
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
        #expect(save == PumpSoundsSave(snooze: .refused, sounds: nil))
        #expect(rig.pump.arrivals(of: SetPumpSoundsRequest.self).isEmpty)
        await rig.settle()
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
        #expect(save == PumpSoundsSave(snooze: .accepted, sounds: .refused))
        #expect(rig.pump.cgmSound == 2)
    }

    /// No answer leaves it unconfirmed, never saved.
    @Test func noAnswerIsUnconfirmed() async {
        let rig = await heldRig { $0.answers[MessageKey(SetPumpAlertSnoozeRequest.self)] = .silent }
        guard let snooze = PumpSnoozeChange(minutes: 30, current: nil) else { return }
        let session = rig.session
        let save = await rig.run(upTo: 150, step: 1) { await session.savePumpSounds(snooze: snooze, sounds: nil) }
        #expect(save == PumpSoundsSave(snooze: .unconfirmed, sounds: nil))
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
