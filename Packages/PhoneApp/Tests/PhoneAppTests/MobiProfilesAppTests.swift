import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The personal profiles through the app: offered on a pump with no screen, every slot read while the screens are
/// open, each write sent through the policy and said in faBolus's words from the pump's read after it, with the
/// Control-IQ rules checked again. A t:slim is offered none.
@MainActor
@Suite struct MobiProfilesAppTests {
    func connected(
        _ profile: ScriptedPump.Profile, waitForSettings: Bool = true, configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.pump.profiles = [
            ScriptedProfile(),
            ScriptedProfile(
                id: 2, name: "Weekend",
                segments: [ScriptedProfile.Segment(startMinute: 0, targetMgdl: 0, statusBits: 0b11011)])
        ]
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        if waitForSettings, model.offersProfiles {
            _ = await phone.until(model) { model.controlIQKnown && model.basalLimitMilliunits != nil }
        }
        await phone.driving(model) { await model.watchProfiles(true) }
        return (phone, model)
    }

    @Test func aMobiOffersTheProfilesAndReadsEverySlot() async {
        let (_, model) = await connected(.mobi())
        #expect(model.offersProfiles)
        #expect(model.personalProfiles?.map(\.name) == ["Weekday", "Weekend"])
        #expect(model.personalProfiles?.last?.segments.first?.targetMgdl == nil)
    }

    @Test func aNewProfileIsSaidByTheNameThePumpHas() async {
        let (phone, model) = await connected(.mobi())
        let draft = ProfileDraft(name: "Travel", active: model.personalProfiles?.first)
        let first = ProfileSegmentValues(startMinute: 0, basalMilliunits: 700, carbRatioMilli: 12_000)
        guard let write = PersonalProfiles.segmentWrite(first, index: nil, in: nil, draft: draft) else {
            Issue.record("no write for a draft's first segment")
            return
        }
        var result = ProfileResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveProfile(write) }
        #expect(result.succeeded && result.message == ProfilesCopy.created("Travel"))
        #expect(result.profile?.name == "Travel")
        #expect(model.personalProfiles?.count == 3)
    }

    /// With Control-IQ on, a profile missing a target isn't made active: nothing is sent.
    @Test func controlIQKeepsAnIncompleteProfileInactive() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = true }
        _ = await phone.until(model) { model.controlIQOn }
        var result = ProfileResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveProfile(.activate(profileID: 2, slot: 1)) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
        await phone.driving(model) {
            result = await model.saveProfile(
                .bolusSettings(
                    profileID: 2, slot: 1, insulinDurationMinutes: 240, carbEntry: true, fields: [.insulinDuration]))
        }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetIDPSettingsRequest.self).isEmpty)
    }

    @Test func activatingSaysTheActiveProfile() async {
        let (phone, model) = await connected(.mobi())
        var result = ProfileResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveProfile(.activate(profileID: 2, slot: 1)) }
        #expect(result == ProfileResult(succeeded: true, message: ProfilesCopy.activated("Weekend")))
        #expect(model.personalProfiles?.first?.name == "Weekend")
    }

    @Test func thePumpsReasonIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.profileWriteStatusType = 1 }
        var result = ProfileResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveProfile(.rename(profileID: 2, slot: 1, name: "Away")) }
        #expect(result == ProfileResult(succeeded: false, message: ProfilesCopy.notSaved(.valuesOutOfRange)))
    }

    @Test func readOnlyStopsEveryProfileWrite() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        var result = ProfileResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveProfile(.rename(profileID: 2, slot: 1, name: "Away")) }
        #expect(!result.succeeded)
        await phone.driving(model) { result = await model.saveProfile(.activate(profileID: 2, slot: 1)) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
    }

    /// Without a recent read of Control-IQ, nothing its rules govern is sent: neither an activation nor a segment.
    @Test func nothingControlIQGovernsGoesWithoutARecentReadOfIt() async {
        let (phone, model) = await connected(.mobi(), waitForSettings: false) {
            $0.answers[MessageKey(ControlIQInfoV2Request.self)] = .silent
        }
        #expect(!model.controlIQKnown)
        var result = ProfileResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.saveProfile(.activate(profileID: 2, slot: 1)) }
        #expect(result == ProfileResult(succeeded: false, message: ProfilesCopy.settingsNotRead))
        let added = ProfileSegmentValues(startMinute: 12 * 60, basalMilliunits: 900)
        await phone.driving(model) {
            result = await model.saveProfile(
                .segment(profileID: 2, slot: 1, index: 0, operation: .add, values: added, fields: [.basal, .startTime]))
        }
        #expect(result == ProfileResult(succeeded: false, message: ProfilesCopy.settingsNotRead))
        #expect(phone.mock.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetIDPSegmentRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersProfiles && model.personalProfiles == nil)
        await phone.driving(model) { _ = await model.saveProfile(.delete(profileID: 2, slot: 1)) }
        #expect(phone.mock.pump.arrivals(of: DeleteIDPRequest.self).isEmpty)
    }

    /// Made active, with the read after it lost: the profile active before isn't named as the active one.
    @Test func anActivationNotReadSinceNamesNoProfile() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = false }
        phone.mock.pump.answers[MessageKey(ProfileStatusRequest.self)] = .silent
        var result: ProfileResult?
        Task { @MainActor in result = await model.saveProfile(.activate(profileID: 2, slot: 1)) }
        #expect(await phone.until(model) { result != nil })
        #expect(result?.succeeded == true && result?.message == ProfilesCopy.activatedNotRead)
        await model.shutdown()
    }
}
