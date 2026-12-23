import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// Control-IQ's settings saved from the phone, on a pump with no screen, as Tandem's Mobi app's Control-IQ screen
/// saves them: in Tandem's bytes with the mask naming what changed, never turned on over an incomplete active
/// profile, counted as saved on a reply with status 0, as Tandem's app counts it, and read back after each write.
/// A t:slim is sent none.
@MainActor
@Suite struct MobiControlIQSettingsTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                $0.controlIQWeight = 150
                $0.controlIQTotalDailyInsulin = 40
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func change(
        _ enabled: Bool, _ changes: ControlIQSettingsChange.Fields, weight: Int = 150, total: Int = 40
    ) -> ControlIQSettingsChange {
        ControlIQSettingsChange(enabled: enabled, weightPounds: weight, totalDailyInsulinUnits: total, changes: changes)
    }

    func save(_ rig: Rig, _ change: ControlIQSettingsChange) async -> ControlIQSettingsWrite? {
        let session = rig.session
        return await rig.run(upTo: 90) { await session.setControlIQSettings(change) }
    }

    /// Turning on: the switch, the weight (u16, pounds), the unit 1, the total and the mask, then ControlIQInfo
    /// read back, so the state holds what the pump reports. The profiles are read for the check.
    @Test func turningOnIsSentInTheExpectedBytesAndReadBack() async {
        let rig = await heldRig()
        let result = await save(rig, change(true, .all, weight: 154, total: 42))
        let reported = ControlIQSettings(enabled: true, weight: 154, weightUnitRaw: 1, totalDailyInsulin: 42)
        #expect(result == ControlIQSettingsWrite(outcome: .accepted, reported: reported))
        let sent = rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).map(\.cargo)
        #expect(sent == [[1, 0x9A, 0, 1, 42, 7]])
        #expect(rig.pump.arrivals(of: IDPSettingsRequest.self).isEmpty == false)
        #expect(await rig.session.state.controlIQSettings?.value == reported)
        #expect(await rig.session.state.controlIQ?.value.isEnabled == true)
    }

    /// A weight alone: every value goes out, and the mask names only the weight, as Tandem's app sends it. Nothing
    /// is asked of the profiles while Control-IQ stays on.
    @Test func aWeightAloneNamesOnlyTheWeight() async {
        let rig = await heldRig { $0.controlIQEnabled = true }
        let profileReads = rig.pump.arrivals(of: IDPSettingsRequest.self).count
        let weightOnly = ControlIQSettingsChange(
            enabled: true, weightPounds: 160, totalDailyInsulinUnits: 40,
            pump: ControlIQSettings(enabled: true, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40))
        let result = await save(rig, weightOnly)
        #expect(result?.outcome == .accepted && result?.reported?.weightPounds == 160)
        let sent = rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).map(\.cargo)
        #expect(sent == [[1, 0xA0, 0, 1, 40, 2]])
        #expect(rig.pump.arrivals(of: IDPSettingsRequest.self).count == profileReads)
    }

    /// Turning off: the pump ends the activity with it, and the read after says so.
    @Test func turningOffIsReadBack() async {
        let rig = await heldRig {
            $0.controlIQEnabled = true
            $0.controlIQUserMode = 1
        }
        let result = await save(rig, change(false, .enabled))
        #expect(result?.outcome == .accepted && result?.reported?.enabled == false)
        #expect(await rig.session.state.controlIQ?.value == ControlIQStatus(isEnabled: false, activity: .normal))
    }

    /// Turning off a pump that holds no weight or total: only the switch is named, both go as 0, and it is sent.
    @Test func turningOffNeedsNoWeightOrTotal() async {
        let rig = await heldRig {
            $0.controlIQEnabled = true
            $0.controlIQWeight = 0
            $0.controlIQTotalDailyInsulin = 0
        }
        let pump = ControlIQSettings(enabled: true, weight: 0, weightUnitRaw: 0, totalDailyInsulin: 0)
        let result = await save(rig, ControlIQSettingsChange(turningOff: pump))
        #expect(result?.outcome == .accepted && result?.reported?.enabled == false)
        let sent = rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).map(\.cargo)
        #expect(sent == [[0, 0, 0, 1, 0, 1]])
    }

    /// A value the pump holds outside what TandemKit sends back, and that the save doesn't name, isn't replaced:
    /// nothing is sent, and the refusal says why.
    @Test func aPumpValueOutsideTheRangeSendsNothing() async {
        let rig = await heldRig {
            $0.controlIQEnabled = true
            $0.controlIQWeight = 10
        }
        let pump = ControlIQSettings(enabled: true, weight: 10, weightUnitRaw: 1, totalDailyInsulin: 40)
        #expect(await save(rig, ControlIQSettingsChange(turningOff: pump)) == .notSent(.pumpValueOutOfRange))
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }

    /// Status 0 is saved whatever bits come beside it, as Tandem's app judges the reply: no reasons are shown,
    /// and the read after it shows what the pump took.
    @Test func statusZeroIsSavedWhateverTheBits() async {
        let rig = await heldRig { $0.controlIQSettingsRefusal = 0x80 | 0x20 }
        let result = await save(rig, change(true, .all))
        #expect(result?.outcome == .accepted && result?.pumpRefusal == [])
        #expect(result?.reported?.enabled == true)
        #expect(rig.pump.controlIQSettingsTaken.count == 1)
    }

    /// A refusing status with bits beside it is refused with those reasons; the read after it shows the pump
    /// unchanged.
    @Test func aRefusedStatusGivesItsReasons() async {
        let rig = await heldRig {
            $0.controlIQSettingsWriteStatus = 1
            $0.controlIQSettingsRefusal = 0x80 | 0x20
        }
        let result = await save(rig, change(true, .all))
        #expect(result?.outcome == .refused)
        #expect(result?.pumpRefusal == [.tempRateActive, .weightMissing])
        #expect(result?.reported?.enabled == false)
        #expect(rig.pump.controlIQSettingsTaken.isEmpty)
    }

    @Test func aRefusedStatusIsRefused() async {
        let rig = await heldRig { $0.controlIQSettingsWriteStatus = 1 }
        let result = await save(rig, change(true, .all))
        #expect(result?.outcome == .refused && result?.pumpRefusal == [])
        #expect(result?.reported?.enabled == false)
    }

    /// An active profile with carbs off is never turned on: nothing is sent.
    @Test func anIncompleteActiveProfileSendsNothing() async {
        let rig = await heldRig { $0.profiles = [ScriptedProfile(carbEntry: false)] }
        #expect(await save(rig, change(true, .all)) == .notSent(.activeProfileIncomplete))
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }

    /// Outside Tandem's ranges nothing is sent.
    @Test(arguments: [(19, 40), (441, 40), (150, 4), (150, 201)])
    func outOfRangeSendsNothing(_ weight: Int, _ total: Int) async {
        let rig = await heldRig { $0.controlIQEnabled = true }
        let result = await save(rig, change(true, [.weight, .totalDailyInsulin], weight: weight, total: total))
        #expect(result?.refusal != nil)
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }

    /// Nothing is sent while a bolus is followed: turning Control-IQ on or off changes delivery at once.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig {
            $0.unsupportedReads = []
            $0.controlIQEnabled = true
        }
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
        #expect(await save(rig, change(false, .enabled)) == .notSent())
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }

    /// A second save isn't sent while one is out with its read after.
    @Test func aSecondSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig { $0.controlIQEnabled = true }
        let session = rig.session
        let first = change(true, .weight, weight: 160)
        let second = change(true, .weight, weight: 170)
        let results = await rig.run(upTo: 90) {
            async let a = session.setControlIQSettings(first)
            async let b = session.setControlIQSettings(second)
            return await [a, b]
        }
        #expect(results?.map(\.outcome).contains(.accepted) == true)
        #expect(results?.contains(.notSent(.busy)) == true)
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).count == 1)
    }

    /// No Control-IQ save goes while a profile write is out with its read after: turning on would be checked
    /// against profiles that write may be changing.
    @Test func noSaveWhileAProfileWriteIsOut() async {
        let rig = await heldRig {
            $0.profiles = [ScriptedProfile(), ScriptedProfile(id: 2, name: "Weekend")]
            $0.answers[MessageKey(RenameIDPRequest.self)] = .silent
        }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.readProfiles() } == true)
        let rename = Task { await session.writeProfile(.rename(profileID: 2, slot: 1, name: "Away")) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).count == 1)
        #expect(await session.setControlIQSettings(change(true, .all)) == .notSent(.busy))
        #expect(await session.setControlIQSettings(change(false, .enabled)) == .notSent(.busy))
        await rig.run(for: 90, step: 1)
        _ = await rig.value(of: rename)
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }

    /// The other way round: no profile write goes while a Control-IQ save is out with its read after.
    @Test func noProfileWriteWhileASaveIsOut() async {
        let rig = await heldRig {
            $0.controlIQEnabled = true
            $0.profiles = [ScriptedProfile(), ScriptedProfile(id: 2, name: "Weekend")]
            $0.answers[MessageKey(ChangeControlIQSettingsRequest.self)] = .silent
        }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.readProfiles() } == true)
        let save = Task { await session.setControlIQSettings(change(true, .weight, weight: 160)) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).count == 1)
        let rename = await session.writeProfile(.rename(profileID: 2, slot: 1, name: "Away"))
        #expect(rename.outcome == .notSent && rename.held == .busy)
        await rig.run(for: 90, step: 1)
        #expect(await rig.value(of: save)?.outcome == .unconfirmed)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
    }

    /// An empty reply never counts as saved: TandemKit reads it as status 1, refused.
    @Test func anEmptyReplyIsntSaved() async {
        let rig = await heldRig { $0.controlIQSettingsEmptyReply = true }
        let result = await save(rig, change(true, .all))
        #expect(result?.outcome != .accepted && result?.outcome != .notSent)
        #expect(result?.pumpRefusal == [])
        #expect(result?.reported?.enabled == false)
    }

    /// A t:slim's Control-IQ is set on its own screen: faBolus sends it nothing.
    @Test func aTslimIsSentNothing() async {
        let rig = await heldRig(.tslim)
        #expect(await save(rig, change(true, .all)) == .notSent())
        #expect(rig.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }
}
