import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The quick bolus settings through the app: offered on a pump with no screen, read as the screen opens, each save
/// sent through the policy and said in faBolus's words from the pump's answer and the read after it. A t:slim is
/// offered none.
@MainActor
@Suite struct MobiQuickBolusAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func open(_ phone: Phone, _ model: AppModel) async -> Bool {
        var read = false
        await phone.driving(model) { read = await model.refreshQuickBolusSettings() }
        return read
    }

    func save(_ phone: Phone, _ model: AppModel, _ change: QuickBolusChange) async -> QuickBolusResult {
        var result = QuickBolusResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveQuickBolus(change) }
        return result
    }

    @Test func aMobiOffersTheSettingsAndSaysWhatThePumpReports() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.offersQuickBolus)
        #expect(await open(phone, model))
        #expect(model.quickBolusSettings?.enabled == false)
        let change = QuickBolusChange(
            enabled: true, increment: .units, unitsIncrementMilliunits: 2000, carbsIncrementMilligrams: 2000,
            pump: model.quickBolusSettings)
        let result = await save(phone, model, change)
        let reported = QuickBolusSettings(
            enabled: true, increment: .units, unitsIncrementMilliunits: 2000, carbsIncrementMilligrams: 2000)
        #expect(
            result == QuickBolusResult(succeeded: true, message: QuickBolusCopy.saved(reported), settings: reported))
        #expect(await phone.until(model) { model.quickBolusSettings == reported })
    }

    /// The screen edits only a report from since it opened: one kept from before isn't offered, and a read made
    /// from then on is.
    @Test func onlyAReportSinceTheScreenOpenedIsEdited() async {
        let (phone, model) = await connected(.mobi())
        #expect(await open(phone, model))
        #expect(model.quickBolusSettings != nil)
        let opened = model.now.addingTimeInterval(1)
        #expect(model.quickBolusSettings(readSince: opened) == nil)
        await phone.run(model, for: 5)
        #expect(await open(phone, model))
        #expect(model.quickBolusSettings(readSince: opened) == model.quickBolusSettings)
    }

    /// Grams over an active segment with no carb ratio are refused in words, and nothing is sent.
    @Test func gramsWithoutACarbRatioAreRefused() async {
        let (phone, model) = await connected(.mobi()) {
            $0.profiles = [ScriptedProfile(segments: [ScriptedProfile.Segment(startMinute: 0, statusBits: 31 & ~2)])]
        }
        _ = await open(phone, model)
        let change = QuickBolusChange(
            enabled: true, increment: .grams, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 5000,
            pump: model.quickBolusSettings)
        let result = await save(phone, model, change)
        let words = QuickBolusCopy.refusal(.carbRatioMissing) ?? ""
        #expect(result == QuickBolusResult(succeeded: false, message: words, sent: false))
        #expect(phone.mock.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
        #expect(model.activeSegmentHasCarbRatio == false)
    }

    @Test func readOnlyStopsTheSave() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        let change = QuickBolusChange(
            enabled: true, increment: .units, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000,
            changes: .all)
        let result = await save(phone, model, change)
        #expect(!result.succeeded && !result.sent)
        #expect(phone.mock.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
    }

    /// Each way the write can end, in words. A taken write with no read after it is never called saved. The read
    /// after the write comes back with the result, so the screen can show it before the app's copy catches up.
    @Test func theWordsFollowEachOutcome() {
        func result(_ write: QuickBolusWrite) -> QuickBolusResult { AppModel.quickBolusResult(write) }
        let pump = QuickBolusSettings(
            enabled: true, increment: .grams, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 5000)
        #expect(result(QuickBolusWrite(outcome: .unconfirmed)).message == QuickBolusCopy.unconfirmed)
        #expect(result(QuickBolusWrite(outcome: .refused, reported: pump)).message == QuickBolusCopy.notSaved)
        #expect(result(QuickBolusWrite(outcome: .refused, reported: pump)).settings == pump)
        #expect(
            result(QuickBolusWrite(outcome: .accepted))
                == QuickBolusResult(succeeded: false, message: QuickBolusCopy.unconfirmed))
        #expect(result(QuickBolusWrite(outcome: .accepted, reported: pump)).settings == pump)
        // Held back by the session's own checks, with no refusal: the words say why it wasn't sent.
        #expect(
            result(.notSent()) == QuickBolusResult(succeeded: false, message: QuickBolusCopy.notSentBusy, sent: false))
        #expect(result(.notSent(.carbRatioMissing)).message == QuickBolusCopy.refusal(.carbRatioMissing))
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersQuickBolus)
        #expect(await open(phone, model) == false)
        let change = QuickBolusChange(
            enabled: true, increment: .units, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000,
            changes: .all)
        let result = await save(phone, model, change)
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetQuickBolusSettingsRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: PumpGlobalsRequest.self).isEmpty)
    }
}
