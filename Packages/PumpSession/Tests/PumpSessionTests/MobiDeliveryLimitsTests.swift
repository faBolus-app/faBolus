import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The delivery limits on a pump with no screen, as Tandem's Mobi app's Delivery Limits screen saves them: the basal
/// limit first and the max bolus only once it's taken, a basal limit never below a profile's rate, each in Tandem's
/// bytes, and each setting read back after its write. A t:slim is sent none.
@MainActor
@Suite struct MobiDeliveryLimitsTests {
    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                $0.profiles = [
                    ScriptedProfile(),
                    ScriptedProfile(
                        id: 2, name: "Weekend",
                        segments: [
                            ScriptedProfile.Segment(startMinute: 0, basalMilliunitsPerHour: 600),
                            ScriptedProfile.Segment(startMinute: 8 * 60, basalMilliunitsPerHour: 2_250)
                        ])
                ]
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func save(_ rig: Rig, _ change: DeliveryLimitsChange) async -> DeliveryLimitsWrite? {
        let session = rig.session
        return await rig.run(upTo: 90) { await session.setDeliveryLimits(change) }
    }

    /// Both changed: SetMaxBasalLimit (u32 milliunits an hour) goes before SetMaxBolusLimit (u16 milliunits), and
    /// each setting is read back, so the state holds what the pump reports.
    @Test func theBasalLimitGoesFirstAndBothAreReadBack() async {
        let rig = await heldRig()
        let result = await save(rig, DeliveryLimitsChange(maxBolusUnits: 12, basalLimitMilliunits: 2_500))
        #expect(
            result
                == DeliveryLimitsWrite(
                    basalLimit: .accepted, maxBolus: .accepted, reportedBasalLimitMilliunits: 2_500,
                    reportedMaxBolusMilliunits: 12_000))
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).map(\.cargo) == [[0xC4, 0x09, 0, 0]])
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).map(\.cargo) == [[0xE0, 0x2E]])
        #expect(rig.pump.basalLimitsSet == [2_500] && rig.pump.maxBolusLimitsSet == [12_000])
        #expect(await rig.session.state.maxBasalUnitsPerHour?.value == 2.5)
        #expect(await rig.session.state.maxBolusUnits?.value == 12)
    }

    /// Only what changed is sent.
    @Test func aMaxBolusAloneSendsNoBasalLimit() async {
        let rig = await heldRig()
        let result = await save(rig, DeliveryLimitsChange(maxBolusUnits: 8))
        #expect(result == DeliveryLimitsWrite(maxBolus: .accepted, reportedMaxBolusMilliunits: 8_000))
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
    }

    /// A refused basal limit stops the max bolus: it isn't sent, as Tandem's app doesn't send it.
    @Test func aRefusedBasalLimitSendsNoMaxBolus() async {
        let rig = await heldRig { $0.basalLimitWriteStatus = 1 }
        let result = await save(rig, DeliveryLimitsChange(maxBolusUnits: 12, basalLimitMilliunits: 2_500))
        #expect(result?.basalLimit == .refused && result?.maxBolus == .notSent)
        #expect(result?.reportedBasalLimitMilliunits == 3_000)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
        #expect(await rig.session.state.maxBasalUnitsPerHour?.value == 3)
    }

    /// The basal limit taken and the max bolus refused: each says how it went.
    @Test func aRefusedMaxBolusAfterATakenBasalLimit() async {
        let rig = await heldRig { $0.maxBolusLimitWriteStatus = 1 }
        let result = await save(rig, DeliveryLimitsChange(maxBolusUnits: 12, basalLimitMilliunits: 2_500))
        #expect(result?.basalLimit == .accepted && result?.maxBolus == .refused)
        #expect(result?.reportedMaxBolusMilliunits == 25_000)
        #expect(await rig.session.state.maxBolusUnits?.value == 25)
    }

    /// Below the highest basal of any profile (here a profile that isn't active) nothing is sent; equal to it is
    /// sent. The profiles are read for the check.
    @Test func noBasalLimitBelowAProfilesRate() async {
        let rig = await heldRig()
        let below = await save(rig, DeliveryLimitsChange(maxBolusUnits: 12, basalLimitMilliunits: 2_249))
        #expect(below == .notSent(.basalLimitBelowProfiles(highestMilliunits: 2_250)))
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: IDPSegmentRequest.self).map(\.cargo).contains([2, 1]))
        let equal = await save(rig, DeliveryLimitsChange(basalLimitMilliunits: 2_250))
        #expect(equal == DeliveryLimitsWrite(basalLimit: .accepted, reportedBasalLimitMilliunits: 2_250))
    }

    /// Outside Tandem's ranges nothing is sent.
    @Test(arguments: [
        DeliveryLimitsChange(maxBolusUnits: 26), DeliveryLimitsChange(maxBolusUnits: 0),
        DeliveryLimitsChange(basalLimitMilliunits: 199), DeliveryLimitsChange(basalLimitMilliunits: 15_001)
    ])
    func outOfRangeSendsNothing(_ change: DeliveryLimitsChange) async {
        let rig = await heldRig()
        #expect(await save(rig, change)?.refusal != nil)
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
    }

    /// Nothing is sent while a bolus is followed: the limits bound the bolus and basal the pump delivers.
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
        let result = await save(rig, DeliveryLimitsChange(maxBolusUnits: 12, basalLimitMilliunits: 2_500))
        #expect(result == .notSent())
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
    }

    /// A second save isn't sent while one is out with its reads after.
    @Test func aSecondSaveWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let results = await rig.run(upTo: 90) {
            async let first = session.setDeliveryLimits(DeliveryLimitsChange(maxBolusUnits: 12))
            async let second = session.setDeliveryLimits(DeliveryLimitsChange(maxBolusUnits: 10))
            return await [first, second]
        }
        #expect(results?.map(\.maxBolus).contains(.accepted) == true)
        #expect(results?.contains(.notSent(.busy)) == true)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).count == 1)
    }

    /// No limits save goes while a profile write is out with its read after: the basal limit would be checked
    /// against profiles that write may be changing.
    @Test func noSaveWhileAProfileWriteIsOut() async {
        let rig = await heldRig { $0.answers[MessageKey(RenameIDPRequest.self)] = .silent }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.readProfiles() } == true)
        let rename = Task { await session.writeProfile(.rename(profileID: 2, slot: 1, name: "Away")) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).count == 1)
        #expect(await session.setDeliveryLimits(DeliveryLimitsChange(maxBolusUnits: 12)) == .notSent(.busy))
        #expect(
            await session.setDeliveryLimits(DeliveryLimitsChange(basalLimitMilliunits: 2_500)) == .notSent(.busy))
        await rig.run(for: 90, step: 1)
        _ = await rig.value(of: rename)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
    }

    /// The other way round: no profile write goes while a limits save is out with its reads after.
    @Test func noProfileWriteWhileASaveIsOut() async {
        let rig = await heldRig { $0.answers[MessageKey(SetMaxBolusLimitRequest.self)] = .silent }
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.readProfiles() } == true)
        let save = Task { await session.setDeliveryLimits(DeliveryLimitsChange(maxBolusUnits: 12)) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).count == 1)
        let rename = await session.writeProfile(.rename(profileID: 2, slot: 1, name: "Away"))
        #expect(rename.outcome == .notSent && rename.held == .busy)
        await rig.run(for: 90, step: 1)
        #expect(await rig.value(of: save)?.maxBolus == .unconfirmed)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
    }

    /// A t:slim's limits are set on its own screen: faBolus sends it neither write.
    @Test func aTslimIsSentNeither() async {
        let rig = await heldRig(.tslim)
        let result = await save(rig, DeliveryLimitsChange(maxBolusUnits: 12, basalLimitMilliunits: 2_500))
        #expect(result == .notSent())
        #expect(rig.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
    }
}
