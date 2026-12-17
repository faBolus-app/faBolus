import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var managesDeliveryLimits: Bool {
        connectionCapabilities?.managementActions.contains(.deliveryLimits) == true && state.link.isConnected
    }

    /// Saves the pump's delivery limits as Tandem's Mobi app's Delivery Limits screen does: the basal limit first
    /// (SetMaxBasalLimit), then the max bolus (SetMaxBolusLimit) only once the pump has taken the basal limit. A
    /// basal limit below the highest basal of any segment of any profile is never sent, checked against every
    /// profile read again now. After each write its setting is read again whatever the answer (BasalLimitSettings,
    /// GlobalMaxBolusSettings), and waited for, so the screen shows what the pump has rather than what was asked.
    public func setDeliveryLimits(_ change: DeliveryLimitsChange) async -> DeliveryLimitsWrite {
        guard managesDeliveryLimits else { return .notSent() }
        var profiles: [PersonalProfile]?
        if change.basalLimitMilliunits != nil {
            // Read now rather than taken from an earlier read, so a profile changed since counts. A read that
            // doesn't come back whole sends nothing.
            profiles = await readProfiles() ? state.personalProfiles?.value : nil
        }
        if let refusal = DeliveryLimits.check(change, profiles: profiles) { return .notSent(refusal) }
        var result = DeliveryLimitsWrite()
        if let limit = change.basalLimitMilliunits {
            guard let request = try? SetMaxBasalLimitRequest(maxHourlyBasalMilliunits: UInt32(limit)) else {
                return .notSent(.basalLimitOutOfRange)
            }
            let outcome = await signedWrite(request) { ($0 as? SetMaxBasalLimitResponse)?.status }
            result.basalLimit = outcome
            result.reportedBasalLimitMilliunits = await readBasalLimit()
            // An unconfirmed basal limit stops the max bolus too: Tandem's app sends it only after a success.
            guard outcome == .accepted else {
                if change.maxBolusUnits != nil { result.maxBolus = .notSent }
                return result
            }
        }
        if let units = change.maxBolusUnits {
            guard let request = try? SetMaxBolusLimitRequest(maxBolusMilliunits: units * 1000) else {
                result.maxBolus = .notSent
                return result
            }
            result.maxBolus = await signedWrite(request) { ($0 as? SetMaxBolusLimitResponse)?.status }
            result.reportedMaxBolusMilliunits = await readMaxBolus()
            // A dose is checked against the max bolus in the calculator's settings, which the dose reads fresh
            // anyway; read them now too, so the bolus screen agrees with this one before then.
            let snapshot = BolusCalcDataSnapshotRequest()
            if !queue.contains(where: { MessageKey($0.message) == MessageKey(snapshot) }) {
                enqueue([snapshot], priority: .status)
            }
        }
        return result
    }

    /// The pump's basal limit, milliunits an hour, from a read now; nil when it doesn't come back whole. The reply
    /// is published as any other read's is.
    private func readBasalLimit() async -> Int? {
        guard case .reply(let reply) = await exchange(BasalLimitSettingsRequest(), priority: .user),
            let m = reply.message as? BasalLimitSettingsResponse,
            m.cargo.count >= BasalLimitSettingsResponse.props.size, m.basalLimit > 0
        else { return nil }
        return m.basalLimit
    }

    /// The pump's max bolus, milliunits, from a read now; nil when it doesn't come back whole.
    private func readMaxBolus() async -> Int? {
        guard case .reply(let reply) = await exchange(GlobalMaxBolusSettingsRequest(), priority: .user),
            let m = reply.message as? GlobalMaxBolusSettingsResponse,
            m.cargo.count >= GlobalMaxBolusSettingsResponse.props.size, m.maxBolus > 0
        else { return nil }
        return m.maxBolus
    }
}
