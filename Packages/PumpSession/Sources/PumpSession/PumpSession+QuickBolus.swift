import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var managesQuickBolus: Bool {
        connectionCapabilities?.managementActions.contains(.quickBolus) == true && state.link.isConnected
    }

    /// Saves the pump's quick bolus settings as Tandem's Mobi app's Quick Bolus screen does (SetQuickBolusSettings):
    /// the switch, the step type and both steps, with the mask naming those that changed. Dose path: the settings
    /// turn on a bolus given from the pump's button and set the size of each press, so grams are never sent unless
    /// the segment of the active profile running now has a carb ratio, checked against the profiles read again now
    /// and the pump's clock. Whatever the answer, PumpGlobals is read again and waited for, so the screen shows what
    /// the pump has rather than what was asked; a status-0 reply whose read doesn't come back whole counts as
    /// unconfirmed, as Tandem's app counts it as not saved.
    public func setQuickBolus(_ change: QuickBolusChange) async -> QuickBolusWrite {
        guard managesQuickBolus else { return .notSent() }
        var profiles: [PersonalProfile]?
        var pumpMinute: Int?
        if change.needsCarbRatio {
            // Read now rather than taken from an earlier read, so a profile changed since counts. A read that
            // doesn't come back whole sends nothing.
            profiles = await readProfiles() ? state.personalProfiles?.value : nil
            pumpMinute = anchor.map { QuickBolus.pumpMinuteOfDay(pumpTime: $0.pumpTime(at: clock())) }
        }
        if let refusal = QuickBolus.check(change, profiles: profiles, pumpMinute: pumpMinute) {
            return .notSent(refusal)
        }
        guard
            let request = SetQuickBolusSettingsRequest(
                enabled: change.enabled, increment: change.increment == .grams ? .carbGrams : .insulinUnits,
                unitsIncrementMilliunits: change.unitsIncrementMilliunits,
                carbsIncrementMilligrams: change.carbsIncrementMilligrams, changeBitmask: Int(change.changes.rawValue))
        else { return .notSent(.stepNotOffered) }
        var outcome = await signedWrite(request) { ($0 as? SetQuickBolusSettingsResponse)?.status }
        let reported = await readQuickBolusSettings()
        if outcome == .accepted && reported == nil { outcome = .unconfirmed }
        return QuickBolusWrite(outcome: outcome, reported: reported)
    }

    /// The quick bolus settings from a read now (PumpGlobals), on a pump whose quick bolus is set from the phone;
    /// nil when it doesn't come back whole. The reply is published as any other read's is. The screen reads them
    /// as it opens, as Tandem's Mobi app does.
    @discardableResult
    public func readQuickBolusSettings() async -> QuickBolusSettings? {
        guard managesQuickBolus,
            case .reply(let reply) = await exchange(PumpGlobalsRequest(), priority: .user),
            let m = reply.message as? PumpGlobalsResponse
        else { return nil }
        return PumpReadings.quickBolusSettings(m)
    }
}
