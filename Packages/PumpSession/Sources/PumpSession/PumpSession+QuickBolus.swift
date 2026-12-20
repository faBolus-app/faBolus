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
        // The settings let the pump's button give a bolus, so, as for a temp rate or a profile, nothing goes while a
        // bolus is under way or being prepared.
        guard managesQuickBolus, !bolusUnderway, preparingDose == 0 else { return .notSent() }
        // Nor beside another quick bolus save, nor beside a profile write and the slot read after it: grams are
        // checked against the profiles, which that write may be changing. A profile write waits for this the same
        // way (`profileWriteHold`).
        if quickBolusWriteUnderway || profileWriteUnderway { return .notSent(.busy) }
        quickBolusWriteUnderway = true
        defer { quickBolusWriteUnderway = false }
        var profiles: [PersonalProfile]?
        var pumpMinute: Int?
        if change.needsCarbRatio {
            // Read now rather than taken from an earlier read, so a profile changed since counts. A read that
            // doesn't come back whole sends nothing.
            profiles = await readProfiles() ? state.personalProfiles?.value : nil
            // That read is a long chain: a bolus started or a dose begun meanwhile holds the save back too.
            guard !bolusUnderway, preparingDose == 0 else { return .notSent() }
            pumpMinute = anchor.map { QuickBolus.pumpMinuteOfDay(pumpTime: $0.pumpTime(at: clock())) }
        }
        if let refusal = QuickBolus.check(change, profiles: profiles, pumpMinute: pumpMinute) {
            return .notSent(refusal)
        }
        // The check above refuses every step TandemKit won't build, a held one included, so a nil here is one the
        // two disagree on: nothing is sent, and the user is told so.
        guard let request = built(Self.quickBolusRequest(change), "SetQuickBolusSettings") else {
            return .notSent(.stepNotOffered)
        }
        // The reply has only its status; a short or empty one never counts as saved (TandemKit fails it closed).
        var outcome = await signedWrite(request) { ($0 as? SetQuickBolusSettingsResponse)?.status }
        let reported = await readQuickBolusSettings()
        if outcome == .accepted && reported == nil { outcome = .unconfirmed }
        return QuickBolusWrite(outcome: outcome, reported: reported)
    }

    /// The write, or nil when TandemKit won't build it: a step outside Tandem's choices, even one the pump holds,
    /// or a mask past a byte.
    static func quickBolusRequest(_ change: QuickBolusChange) -> SetQuickBolusSettingsRequest? {
        SetQuickBolusSettingsRequest(
            enabled: change.enabled, increment: change.increment == .grams ? .carbGrams : .insulinUnits,
            unitsIncrementMilliunits: change.unitsIncrementMilliunits,
            carbsIncrementMilligrams: change.carbsIncrementMilligrams, changeBitmask: Int(change.changes.rawValue))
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
