import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Control-IQ's settings through the app: offered on a pump with no screen, each save sent through the policy and
/// said in faBolus's words from the pump's answer and the read after it. A t:slim is offered none.
@MainActor
@Suite struct MobiControlIQSettingsAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        phone.mock.pump.controlIQWeight = 150
        phone.mock.pump.controlIQTotalDailyInsulin = 40
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    func save(_ phone: Phone, _ model: AppModel, _ change: ControlIQSettingsChange) async -> ControlIQSettingsResult {
        var result = ControlIQSettingsResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.saveControlIQSettings(change) }
        return result
    }

    @Test func aMobiOffersTheSettingsAndSaysWhatThePumpReports() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.offersControlIQSettings)
        #expect(model.controlIQSettings?.weightPounds == 150)
        let change = ControlIQSettingsChange(
            enabled: true, weightPounds: 154, totalDailyInsulinUnits: 42, pump: model.controlIQSettings)
        let result = await save(phone, model, change)
        let reported = ControlIQSettings(enabled: true, weight: 154, weightUnitRaw: 1, totalDailyInsulin: 42)
        #expect(
            result
                == ControlIQSettingsResult(
                    succeeded: true, message: ControlIQSettingsCopy.saved(reported), settings: reported))
        #expect(await phone.until(model) { model.controlIQSettings == reported })
        #expect(model.controlIQOn)
    }

    /// Settings read longer ago than the settings window are not read: the screen builds no change from them.
    @Test func oldSettingsAreNotRead() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.controlIQSettings != nil)
        phone.mock.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = .silent
        await phone.run(model, for: model.freshness.settingsStatusStaleAfter + 60, step: 10)
        #expect(model.controlIQSettings == nil)
        phone.mock.pump.answers[MessageKey(ControlIQInfoV2Request.self)] = nil
        await phone.run(model, for: 11 * 60, step: 10)
        #expect(await phone.until(model) { model.controlIQSettings?.weightPounds == 150 })
    }

    /// Turning on over an active profile with carbs off is refused in words, and nothing is sent.
    @Test func anIncompleteActiveProfileIsRefused() async {
        let (phone, model) = await connected(.mobi()) { $0.profiles = [ScriptedProfile(carbEntry: false)] }
        let change = ControlIQSettingsChange(
            enabled: true, weightPounds: 150, totalDailyInsulinUnits: 40, pump: model.controlIQSettings)
        let result = await save(phone, model, change)
        let words = ControlIQSettingsCopy.refusal(.activeProfileIncomplete) ?? ""
        #expect(result == ControlIQSettingsResult(succeeded: false, message: words, sent: false))
        #expect(phone.mock.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
        #expect(model.activeProfileCompleteForControlIQ == false)
    }

    /// The reasons a refusing reply gives are said.
    @Test func thePumpsReasonsAreSaid() async {
        let (phone, model) = await connected(.mobi()) {
            $0.controlIQSettingsWriteStatus = 1
            $0.controlIQSettingsRefusal = 0x80
        }
        let change = ControlIQSettingsChange(
            enabled: true, weightPounds: 150, totalDailyInsulinUnits: 40, pump: model.controlIQSettings)
        let result = await save(phone, model, change)
        #expect(!result.succeeded && result.sent)
        #expect(result.message == ControlIQSettingsCopy.pumpRefused(.tempRateActive))
        #expect(result.settings?.enabled == false)
        #expect(!model.controlIQOn)
    }

    @Test func readOnlyStopsTheSave() async {
        let (phone, model) = await connected(.mobi()) { $0.controlIQEnabled = true }
        model.settings.phoneReadOnly = true
        let change = ControlIQSettingsChange(
            enabled: false, weightPounds: 150, totalDailyInsulinUnits: 40, pump: model.controlIQSettings)
        let result = await save(phone, model, change)
        #expect(!result.succeeded && !result.sent)
        #expect(phone.mock.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }

    /// Each way the write can end, in words.
    @Test func theWordsFollowEachOutcome() {
        func result(_ write: ControlIQSettingsWrite) -> ControlIQSettingsResult {
            AppModel.controlIQSettingsResult(write)
        }
        #expect(result(ControlIQSettingsWrite(outcome: .unconfirmed)).message == ControlIQSettingsCopy.unconfirmed)
        #expect(result(ControlIQSettingsWrite(outcome: .refused)).message == ControlIQSettingsCopy.notSaved)
        #expect(result(ControlIQSettingsWrite(outcome: .accepted)).message == ControlIQSettingsCopy.savedNotRead)
        #expect(!result(ControlIQSettingsWrite(outcome: .notSent)).sent)
        // Held back by the session, with no refusal of its own: said as busy, not as a bare "not sent".
        #expect(result(.notSent()).message == ControlIQSettingsCopy.notSentBusy)
        #expect(result(.notSent(.profilesNotRead)).message == ControlIQSettingsCopy.refusal(.profilesNotRead))
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersControlIQSettings)
        let change = ControlIQSettingsChange(
            enabled: true, weightPounds: 150, totalDailyInsulinUnits: 40, changes: .all)
        let result = await save(phone, model, change)
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: ChangeControlIQSettingsRequest.self).isEmpty)
    }
}
