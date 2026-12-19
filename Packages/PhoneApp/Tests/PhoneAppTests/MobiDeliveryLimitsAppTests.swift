import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The delivery limits through the app: offered on a pump with no screen, each save sent through the policy and
/// said in faBolus's words from the pump's answers and the reads after them. A t:slim is offered none.
@MainActor
@Suite struct MobiDeliveryLimitsAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        phone.mock.pump.profiles = [
            ScriptedProfile(),
            ScriptedProfile(
                id: 2, name: "Weekend",
                segments: [ScriptedProfile.Segment(startMinute: 0, basalMilliunitsPerHour: 1_800)])
        ]
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func save(_ phone: Phone, _ model: AppModel, _ change: DeliveryLimitsChange) async -> DeliveryLimitsResult {
        var result = DeliveryLimitsResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveDeliveryLimits(change) }
        return result
    }

    @Test func aMobiOffersTheLimitsAndSaysWhatThePumpReports() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.offersDeliveryLimits)
        let result = await save(phone, model, DeliveryLimitsChange(maxBolusUnits: 15, basalLimitMilliunits: 2_000))
        #expect(
            result
                == DeliveryLimitsResult(
                    succeeded: true,
                    message: DeliveryLimitsCopy.saved(maxBolusMilliunits: 15_000, basalLimitMilliunits: 2_000),
                    maxBolusMilliunits: 15_000, basalLimitMilliunits: 2_000))
        _ = await phone.until(model) { model.basalLimitMilliunits == 2_000 }
        #expect(model.maxBolusLimitMilliunits == 15_000)
    }

    /// A basal limit under a profile that isn't active is refused in words, and nothing is sent.
    @Test func aBasalLimitUnderAnyProfileIsRefused() async {
        let (phone, model) = await connected(.mobi())
        let result = await save(phone, model, DeliveryLimitsChange(basalLimitMilliunits: 1_500))
        let words = DeliveryLimitsCopy.refusal(.basalLimitBelowProfiles(highestMilliunits: 1_800))
        #expect(result == DeliveryLimitsResult(succeeded: false, message: words ?? "", sent: false))
        #expect(phone.mock.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
        #expect(await phone.until(model) { model.highestProfileBasalMilliunits == 1_800 })
    }

    @Test func aRefusedBasalLimitSaysTheMaxBolusWasntSent() async {
        let (phone, model) = await connected(.mobi()) { $0.basalLimitWriteStatus = 1 }
        let result = await save(phone, model, DeliveryLimitsChange(maxBolusUnits: 15, basalLimitMilliunits: 2_000))
        #expect(!result.succeeded && result.sent)
        #expect(result.message == DeliveryLimitsCopy.basalNotSaved)
        // The pump's limit as the read after the refusal reported it, for the screen to go back to.
        #expect(result.basalLimitMilliunits == 3_000)
        #expect(phone.mock.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
    }

    @Test func readOnlyStopsTheSave() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        let result = await save(phone, model, DeliveryLimitsChange(maxBolusUnits: 15))
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
    }

    /// Each way the writes can end, in words.
    @Test func theWordsFollowEachOutcome() {
        func words(_ write: DeliveryLimitsWrite) -> String { AppModel.deliveryLimitsResult(write).message }
        let basalOnly = DeliveryLimitsWrite(basalLimit: .accepted, maxBolus: .refused)
        #expect(words(basalOnly) == DeliveryLimitsCopy.basalSavedMaxBolusNot)
        let lost = DeliveryLimitsWrite(basalLimit: .unconfirmed, maxBolus: .notSent)
        #expect(words(lost) == DeliveryLimitsCopy.unconfirmed)
        #expect(words(DeliveryLimitsWrite(maxBolus: .refused)) == DeliveryLimitsCopy.notSaved)
        #expect(words(DeliveryLimitsWrite(basalLimit: .notSent)) == DeliveryLimitsCopy.notSent)
        #expect(!AppModel.deliveryLimitsResult(DeliveryLimitsWrite(basalLimit: .notSent)).sent)
        // Nothing tried: the session held the save back.
        #expect(words(DeliveryLimitsWrite()) == DeliveryLimitsCopy.notSentBusy)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersDeliveryLimits)
        let result = await save(phone, model, DeliveryLimitsChange(maxBolusUnits: 15, basalLimitMilliunits: 2_000))
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetMaxBolusLimitRequest.self).isEmpty)
    }
}
