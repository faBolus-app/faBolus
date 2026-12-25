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
        // The max bolus held back by a bolus, not refused: never said as the pump's no.
        let held = DeliveryLimitsWrite(basalLimit: .accepted, maxBolus: .notSent)
        #expect(words(held) == DeliveryLimitsCopy.basalSavedMaxBolusNotSent)
        let lost = DeliveryLimitsWrite(
            basalLimit: .unconfirmed, maxBolus: .notSent, reportedBasalLimitMilliunits: 3_000)
        #expect(words(lost) == DeliveryLimitsCopy.unconfirmed)
        // With no read after it either, what shows isn't called what the pump has.
        #expect(
            words(DeliveryLimitsWrite(basalLimit: .unconfirmed, maxBolus: .notSent))
                == DeliveryLimitsCopy.unconfirmedNotRead)
        #expect(words(DeliveryLimitsWrite(maxBolus: .unconfirmed)) == DeliveryLimitsCopy.unconfirmedNotRead)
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

    /// A max bolus write whose answer and read after are both lost: the limit read before it isn't shown as the pump's
    /// until the pump reports one again.
    @Test func aLimitNotReadSinceItsWriteIsUnknown() async {
        let (phone, model) = await connected(.mobi())
        #expect(await phone.until(model) { model.maxBolusLimitMilliunits == 25_000 })
        let read = MessageKey(GlobalMaxBolusSettingsRequest.self)
        phone.mock.pump.nextAnswers[MessageKey(SetMaxBolusLimitRequest.self)] = [.actedWithoutReply]
        phone.mock.pump.answers[read] = .silent
        var result = DeliveryLimitsResult(succeeded: true, message: "")
        Task { @MainActor in result = await model.saveDeliveryLimits(DeliveryLimitsChange(maxBolusUnits: 12)) }
        #expect(await phone.until(model) { !result.succeeded })
        #expect(result.message == DeliveryLimitsCopy.unconfirmedNotRead)
        #expect(model.maxBolusLimitMilliunits == nil)
        phone.mock.pump.answers[read] = nil
        await phone.run(model, for: 11 * 60, step: 5)
        #expect(model.maxBolusLimitMilliunits == 12_000)
        await model.shutdown()
    }

    /// A limit last read too long ago isn't shown as the pump's, as for the basal limit beside it.
    @Test func anOldMaxBolusIsntShown() async {
        let (phone, model) = await connected(.mobi())
        #expect(await phone.until(model) { model.maxBolusLimitMilliunits != nil && model.basalLimitMilliunits != nil })
        phone.mock.transport.pumpWalksAway()
        await phone.run(model, for: model.freshness.settingsStatusStaleAfter + 60, step: 30)
        #expect(model.maxBolusLimitMilliunits == nil && model.basalLimitMilliunits == nil)
        await model.shutdown()
    }
}
