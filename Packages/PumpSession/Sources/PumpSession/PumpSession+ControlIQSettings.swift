import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var managesControlIQSettings: Bool {
        connectionCapabilities?.managementActions.contains(.controlIQSettings) == true && state.link.isConnected
    }

    /// Saves Control-IQ's settings as Tandem's Mobi app's Control-IQ screen does (ChangeControlIQSettings): every
    /// value sent, in pounds, with the mask naming only those that changed. Turning it on is never sent unless the
    /// active profile is complete, checked against the profiles read again now. It counts as saved when the reply's
    /// status is 0, as Tandem's app judges it, whatever bytes 1 and 2 say; those are read only to say why the pump
    /// refused a save whose status isn't 0.
    /// Whatever the answer, ControlIQInfo is read again and waited for, so the screen shows what the pump has
    /// rather than what was asked.
    public func setControlIQSettings(_ change: ControlIQSettingsChange) async -> ControlIQSettingsWrite {
        // Turning Control-IQ on or off changes delivery at once, so, as for a temp rate or a profile, nothing goes
        // while a bolus is under way or being prepared.
        guard managesControlIQSettings, !bolusUnderway, preparingDose == 0 else { return .notSent() }
        // Nor beside another Control-IQ save, nor beside a profile write and the slot read after it: turning on is
        // checked against the profiles, which that write may be changing. A profile write waits for this the same
        // way (`profileWriteHold`).
        if controlIQSettingsWriteUnderway || profileWriteUnderway { return .notSent(.busy) }
        controlIQSettingsWriteUnderway = true
        defer { controlIQSettingsWriteUnderway = false }
        var profiles: [PersonalProfile]?
        if change.turnsOn {
            // Read now rather than taken from an earlier read, so a profile changed since counts. A read that
            // doesn't come back whole sends nothing.
            profiles = await readProfiles() ? state.personalProfiles?.value : nil
            // That read is a long chain: a bolus started or a dose begun meanwhile holds the save back too.
            guard !bolusUnderway, preparingDose == 0 else { return .notSent() }
        }
        if let refusal = ControlIQ.check(change, profiles: profiles) { return .notSent(refusal) }
        // The check above follows TandemKit's own (a named value in range, an unnamed one 0 or in range), so a nil
        // here is one the two disagree on: nothing is sent, and the user is told so.
        guard let request = built(Self.controlIQSettingsRequest(change), "ChangeControlIQSettings") else {
            return .notSent(.pumpValueOutOfRange)
        }
        var pumpRefusal: ControlIQPumpRefusal = []
        let outcome = await signedWrite(request) { message in
            guard let reply = message as? ChangeControlIQSettingsResponse else { return nil }
            // The status alone decides, as in Tandem's app, not TandemKit's `accepted` (which also needs bytes 1
            // and 2 empty). A short or empty reply never counts as saved: TandemKit fails it closed.
            if reply.status != 0 { pumpRefusal = ControlIQPumpRefusal(rawValue: reply.refusal.rawValue) }
            return reply.status
        }
        let reported = await readControlIQSettings()
        return ControlIQSettingsWrite(outcome: outcome, pumpRefusal: pumpRefusal, reported: reported)
    }

    /// The write, always in pounds, or nil when TandemKit won't build it: a value the mask names outside its range,
    /// or one past its field's width.
    static func controlIQSettingsRequest(_ change: ControlIQSettingsChange) -> ChangeControlIQSettingsRequest? {
        ChangeControlIQSettingsRequest(
            enabled: change.enabled, weight: change.weightPounds, weightUnit: .pounds,
            totalDailyInsulinUnits: change.totalDailyInsulinUnits,
            changeMask: ChangeControlIQSettingsRequest.ChangeMask(rawValue: change.changes.rawValue))
    }

    /// Control-IQ's settings from a read now; nil when it doesn't come back whole. The reply is published as any
    /// other read's is, the switch and the activity with it.
    private func readControlIQSettings() async -> ControlIQSettings? {
        guard case .reply(let reply) = await exchange(ControlIQInfoV2Request(), priority: .user),
            let m = reply.message as? ControlIQInfoV2Response, m.cargo.count >= ControlIQInfoV2Response.props.size
        else { return nil }
        return PumpReadings.controlIQSettings(m)
    }
}
