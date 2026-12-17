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
    /// active profile is complete, checked against the profiles read again now. It counts as saved only when the
    /// reply's status is 0 and it names no reason for refusing (bytes 1 and 2), which Tandem's app doesn't look at.
    /// Whatever the answer, ControlIQInfo is read again and waited for, so the screen shows what the pump has
    /// rather than what was asked.
    public func setControlIQSettings(_ change: ControlIQSettingsChange) async -> ControlIQSettingsWrite {
        guard managesControlIQSettings else { return .notSent() }
        var profiles: [PersonalProfile]?
        if change.turnsOn {
            // Read now rather than taken from an earlier read, so a profile changed since counts. A read that
            // doesn't come back whole sends nothing.
            profiles = await readProfiles() ? state.personalProfiles?.value : nil
        }
        if let refusal = ControlIQ.check(change, profiles: profiles) { return .notSent(refusal) }
        guard
            let request = ChangeControlIQSettingsRequest(
                enabled: change.enabled, weight: change.weightPounds, weightUnit: .pounds,
                totalDailyInsulinUnits: change.totalDailyInsulinUnits,
                changeMask: ChangeControlIQSettingsRequest.ChangeMask(rawValue: change.changes.rawValue))
        else { return .notSent(.weightOutOfRange) }
        var pumpRefusal: ControlIQPumpRefusal = []
        var outcome = await signedWrite(request) { message in
            guard let reply = message as? ChangeControlIQSettingsResponse else { return nil }
            pumpRefusal = ControlIQPumpRefusal(rawValue: reply.refusal.rawValue)
            return reply.status
        }
        if outcome == .accepted && !pumpRefusal.isEmpty { outcome = .refused }
        let reported = await readControlIQSettings()
        return ControlIQSettingsWrite(outcome: outcome, pumpRefusal: pumpRefusal, reported: reported)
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
