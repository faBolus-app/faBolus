import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The quick bolus settings saved from the phone, on a pump with no screen, as Tandem's Mobi app's Quick Bolus screen
/// saves them: in Tandem's bytes with the mask naming what changed, grams never sent without a carb ratio in the
/// active profile's segment running now, none while a bolus is followed or another save or a profile write is out,
/// and PumpGlobals read back after each write, a failed read counting against the save. A t:slim is sent none.
@MainActor
@Suite struct MobiQuickBolusTests {
    /// The scripted pump's clock starts at 01:14 of its day.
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

    let unread = QuickBolusSettings(
        enabled: false, increment: .units, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000)

    func change(
        _ enabled: Bool, _ increment: QuickBolusIncrement, units: Int = 500, carbs: Int = 2000
    ) -> QuickBolusChange {
        QuickBolusChange(
            enabled: enabled, increment: increment, unitsIncrementMilliunits: units, carbsIncrementMilligrams: carbs,
            pump: unread)
    }

    func save(_ rig: Rig, _ change: QuickBolusChange) async -> QuickBolusWrite? {
        let session = rig.session
        return await rig.run(upTo: 300) { await session.setQuickBolus(change) }
    }

    /// Opening the screen reads PumpGlobals' quick bolus fields into the state.
    @Test func theSettingsAreReadFromPumpGlobals() async {
        let rig = await heldRig {
            $0.quickBolusEnabled = true
            $0.quickBolusType = 1
            $0.quickBolusUnitsStep = 2000
            $0.quickBolusCarbsStep = 10_000
        }
        let session = rig.session
        let read = await rig.run(upTo: 30) { await session.readQuickBolusSettings() } ?? nil
        let expected = QuickBolusSettings(
            enabled: true, increment: .grams, unitsIncrementMilliunits: 2000, carbsIncrementMilligrams: 10_000)
        #expect(read == expected)
        #expect(await rig.session.state.quickBolus?.value == expected)
    }

    /// A change made elsewhere reaches the state on the pump's global settings notice, so an open screen sees it.
    @Test func aGlobalSettingsNoticeReadsTheSettingsAgain() async {
        let rig = await heldRig()
        rig.pump.quickBolusEnabled = true
        rig.pump.quickBolusUnitsStep = 2000
        rig.transport.qualifyingEvents(.globalPumpSettings)
        await rig.settle()
        let expected = QuickBolusSettings(
            enabled: true, increment: .units, unitsIncrementMilliunits: 2000, carbsIncrementMilligrams: 2000)
        #expect(await rig.session.state.quickBolus?.value == expected)
    }

    /// Turning on in units: the switch, the type, both steps (u16 LE) and the mask, then PumpGlobals read back, so
    /// the state holds what the pump reports. Nothing is asked of the profiles.
    @Test func turningOnInUnitsIsSentInTheExpectedBytesAndReadBack() async {
        let rig = await heldRig()
        let profileReads = rig.pump.arrivals(of: IDPSettingsRequest.self).count
        let result = await save(rig, change(true, .units, units: 1000))
        let reported = QuickBolusSettings(
            enabled: true, increment: .units, unitsIncrementMilliunits: 1000, carbsIncrementMilligrams: 2000)
        #expect(result == QuickBolusWrite(outcome: .accepted, reported: reported))
        let sent = rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).map(\.cargo)
        #expect(sent == [[1, 0, 0xE8, 0x03, 0xD0, 0x07, 1 | 4]])
        #expect(rig.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty == false)
        #expect(rig.pump.arrivals(of: IDPSettingsRequest.self).count == profileReads)
        #expect(await rig.session.state.quickBolus?.value == reported)
    }

    /// Grams over an active segment with a carb ratio: the profiles are read for the check, then the write goes.
    @Test func gramsWithACarbRatioAreSent() async {
        let rig = await heldRig()
        let result = await save(rig, change(true, .grams, carbs: 15_000))
        #expect(result?.outcome == .accepted && result?.reported?.increment == .grams)
        #expect(rig.pump.arrivals(of: IDPSettingsRequest.self).isEmpty == false)
        let sent = rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).map(\.cargo)
        #expect(sent == [[1, 1, 0xF4, 0x01, 0x98, 0x3A, 1 | 2 | 8]])
    }

    /// Grams where the segment running now (from 01:00, by the pump's clock at 01:14) has no carb ratio, though the
    /// midnight one has: nothing is sent.
    @Test func gramsWithoutACarbRatioNowSendNothing() async {
        let rig = await heldRig {
            $0.profiles = [
                ScriptedProfile(segments: [
                    ScriptedProfile.Segment(startMinute: 0),
                    ScriptedProfile.Segment(startMinute: 60, statusBits: 31 & ~2)
                ])
            ]
        }
        #expect(await save(rig, change(true, .grams)) == .notSent(.carbRatioMissing))
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
    }

    /// Profiles that can't be read send no grams.
    @Test func unreadProfilesSendNoGrams() async {
        let rig = await heldRig { $0.answers[MessageKey(ProfileStatusRequest.self)] = .error(code: 0, drops: false) }
        #expect(await save(rig, change(true, .grams)) == .notSent(.activeSegmentNotRead))
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
    }

    /// A status-0 reply whose read back fails is unconfirmed, never saved, as Tandem's app counts it as not saved.
    @Test func aFailedReadBackIsNotSaved() async {
        let rig = await heldRig { $0.answers[MessageKey(PumpGlobalsRequest.self)] = .error(code: 0, drops: false) }
        let result = await save(rig, change(true, .units))
        #expect(result == QuickBolusWrite(outcome: .unconfirmed))
        #expect(rig.pump.quickBolusTaken.count == 1)
    }

    @Test func aRefusedStatusIsRefusedAndReadBack() async {
        let rig = await heldRig { $0.quickBolusWriteStatus = 1 }
        let result = await save(rig, change(true, .units))
        #expect(result?.outcome == .refused && result?.reported == unread)
        #expect(rig.pump.quickBolusTaken.isEmpty)
    }

    /// A step outside Tandem's choices is never sent.
    @Test func aStepNotOfferedSendsNothing() async {
        let rig = await heldRig()
        #expect(await save(rig, change(true, .units, units: 750)) == .notSent(.stepNotOffered))
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
    }

    /// A step the pump holds outside Tandem's choices reads as the pump has it, and a save that leaves it alone sends
    /// nothing: TandemKit won't send it back, and faBolus never sends another in its place.
    @Test func aStepThePumpHoldsIsReadAsItIsAndNeverSentBack() async {
        let rig = await heldRig { $0.quickBolusUnitsStep = 750 }
        let session = rig.session
        let read = await rig.run(upTo: 30) { await session.readQuickBolusSettings() } ?? nil
        #expect(read?.unitsIncrementMilliunits == 750)
        guard let read else { return }
        let turnOn = QuickBolusChange(
            enabled: true, increment: .units, unitsIncrementMilliunits: 750, carbsIncrementMilligrams: 2000, pump: read)
        #expect(turnOn.changes == .enabled)
        #expect(await save(rig, turnOn) == .notSent(.stepHeld(.units)))
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
        // Set to a listed step, it goes, named as changed.
        let listed = QuickBolusChange(
            enabled: true, increment: .units, unitsIncrementMilliunits: 1000, carbsIncrementMilligrams: 2000,
            pump: read)
        #expect(await save(rig, listed)?.outcome == .accepted)
        let sent = rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).map(\.cargo)
        #expect(sent == [[1, 0, 0xE8, 0x03, 0xD0, 0x07, 1 | 4]])
    }

    /// Nothing is sent while a bolus is followed: the settings let the pump's button give a bolus.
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
        #expect(await save(rig, change(true, .units)) == .notSent())
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
    }

    /// A second save isn't sent while one is out with its read after.
    @Test func aSecondSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let first = change(true, .units, units: 1000)
        let second = change(true, .units, units: 2000)
        let results = await rig.run(upTo: 90) {
            async let a = session.setQuickBolus(first)
            async let b = session.setQuickBolus(second)
            return await [a, b]
        }
        #expect(results?.map(\.outcome).contains(.accepted) == true)
        #expect(results?.contains(.notSent(.busy)) == true)
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).count == 1)
    }

    /// No quick bolus save goes while a profile write is out with its read after: grams would be checked against
    /// profiles that write may be changing. Units wait too.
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
        #expect(await session.setQuickBolus(change(true, .units)) == .notSent(.busy))
        #expect(await session.setQuickBolus(change(true, .grams)) == .notSent(.busy))
        await rig.run(for: 90, step: 1)
        _ = await rig.value(of: rename)
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
    }

    /// The other way round: no profile write goes while a quick bolus save is out with its read after.
    @Test func noProfileWriteWhileASaveIsOut() async {
        let rig = await heldRig {
            $0.profiles = [ScriptedProfile(), ScriptedProfile(id: 2, name: "Weekend")]
            $0.answers[MessageKey(SetQuickBolusSettingsRequest.self)] = .silent
        }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.readProfiles() } == true)
        let save = Task { await session.setQuickBolus(change(true, .units, units: 1000)) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).count == 1)
        let rename = await session.writeProfile(.rename(profileID: 2, slot: 1, name: "Away"))
        #expect(rename.outcome == .notSent && rename.held == .busy)
        await rig.run(for: 90, step: 1)
        #expect(await rig.value(of: save)?.outcome == .unconfirmed)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
    }

    /// An empty reply never counts as saved: TandemKit reads it as status 1, refused. The read after still shows
    /// what the pump has.
    @Test func anEmptyReplyIsntSaved() async {
        let rig = await heldRig { $0.quickBolusEmptyReply = true }
        let result = await save(rig, change(true, .units))
        #expect(result?.outcome != .accepted && result?.outcome != .notSent)
        #expect(result?.reported == unread)
        #expect(rig.pump.quickBolusTaken.isEmpty)
    }

    /// A t:slim's quick bolus is set on its own screen: faBolus sends and reads it nothing.
    @Test func aTslimIsSentNothing() async {
        let rig = await heldRig(.tslim)
        #expect(await save(rig, change(true, .units)) == .notSent())
        let session = rig.session
        let read = await rig.run(upTo: 30) { await session.readQuickBolusSettings() } ?? nil
        #expect(read == nil)
        #expect(rig.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty)
    }
}
