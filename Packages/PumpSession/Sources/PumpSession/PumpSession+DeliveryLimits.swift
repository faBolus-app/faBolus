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
        // The limits bound every later bolus and basal rate, so, as for a temp rate or a profile, nothing goes
        // while a bolus is under way or being prepared.
        guard managesDeliveryLimits, !bolusUnderway, preparingDose == 0 else { return .notSent() }
        // Nor beside another limits save, nor beside a profile write and the slot read after it: the basal limit is
        // checked against the profiles, which that write may be changing. A profile write waits for this the same
        // way (`profileWriteHold`).
        if deliveryLimitsWriteUnderway || profileWriteUnderway { return .notSent(.busy) }
        deliveryLimitsWriteUnderway = true
        defer { deliveryLimitsWriteUnderway = false }
        var profiles: [PersonalProfile]?
        if change.basalLimitMilliunits != nil {
            // Read now rather than taken from an earlier read, so a profile changed since counts. A read that
            // doesn't come back whole sends nothing.
            profiles = await readProfiles() ? state.personalProfiles?.value : nil
            // That read is a long chain: a bolus started or a dose begun meanwhile holds the save back too.
            guard !bolusUnderway, preparingDose == 0 else { return .notSent() }
        }
        if let refusal = DeliveryLimits.check(change, profiles: profiles) { return .notSent(refusal) }
        // Both built before either is sent, so a value TandemKit won't build sends neither.
        var basalRequest: SetMaxBasalLimitRequest?
        if let limit = change.basalLimitMilliunits {
            basalRequest = built(Self.basalLimitRequest(milliunits: limit), "SetMaxBasalLimit")
            guard basalRequest != nil else { return .notSent(.basalLimitOutOfRange) }
        }
        var maxBolusRequest: SetMaxBolusLimitRequest?
        if let units = change.maxBolusUnits {
            maxBolusRequest = built(Self.maxBolusLimitRequest(units: units), "SetMaxBolusLimit")
            guard maxBolusRequest != nil else { return .notSent(.maxBolusOutOfRange) }
        }
        var result = DeliveryLimitsWrite()
        if let basalRequest {
            let outcome = await signedWrite(basalRequest) {
                ($0 as? SetMaxBasalLimitResponse).map { $0.accepted ? 0 : max($0.status, 1) }
            }
            result.basalLimit = outcome
            result.reportedBasalLimitMilliunits = await readBasalLimit()
            // An unconfirmed basal limit stops the max bolus too: Tandem's app sends it only after a success.
            guard outcome == .accepted else {
                if maxBolusRequest != nil { result.maxBolus = .notSent }
                return result
            }
        }
        if let maxBolusRequest {
            result.maxBolus = await signedWrite(maxBolusRequest) {
                ($0 as? SetMaxBolusLimitResponse).map { $0.accepted ? 0 : max($0.status, 1) }
            }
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

    /// The basal limit write, or nil when TandemKit won't build it (it throws outside its own range).
    static func basalLimitRequest(milliunits: Int) -> SetMaxBasalLimitRequest? {
        guard let value = UInt32(exactly: milliunits) else { return nil }
        return try? SetMaxBasalLimitRequest(maxHourlyBasalMilliunits: value)
    }

    /// The max bolus write, in milliunits, or nil when TandemKit won't build it.
    static func maxBolusLimitRequest(units: Int) -> SetMaxBolusLimitRequest? {
        let (milliunits, overflow) = units.multipliedReportingOverflow(by: 1000)
        guard !overflow else { return nil }
        return try? SetMaxBolusLimitRequest(maxBolusMilliunits: milliunits)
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
