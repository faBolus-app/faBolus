import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// A temp rate may be written now: a pump managed that way, connected, no other temp rate write out, and no
    /// bolus going or being prepared. An untested write waits while a bolus is followed (an extended bolus's
    /// later part included), so a press then would sit unanswered for hours and change the basal long after.
    var mayWriteTempBasal: Bool {
        connectionCapabilities?.managementActions.contains(.tempBasal) == true && state.link.isConnected
            && !tempRateWriteUnderway && !bolusUnderway && preparingDose == 0
    }

    /// Starts a temp rate of `percent` for `minutes` (SetTempRate), as Tandem's Mobi app's Temp Rate screen does.
    /// It counts as started only when the pump's reply says so twice over: its status and its result (byte 3),
    /// which Tandem's app doesn't look at. Only the result codes Tandem's app names (1 to 3) are refusals; a
    /// status 0 with no result or another one says nothing sure. Either way the basal is read again, so the
    /// screen shows what the pump is doing rather than what was asked.
    public func setTempBasal(percent: Int, minutes: Int) async -> TempBasalStart {
        guard mayWriteTempBasal, TempBasal.canStart(percent: percent, minutes: minutes),
            let request = try? SetTempRateRequest(minutes: minutes, percent: percent)
        else { return TempBasalStart(outcome: .notSent) }
        tempRateWriteUnderway = true
        defer { tempRateWriteUnderway = false }
        var result: Int?
        var outcome = await signedWrite(request) { message in
            guard let reply = message as? SetTempRateResponse else { return nil }
            // -1 when the reply is too short to carry the result.
            result = reply.temporaryBasalType
            return reply.status
        }
        let refusal = result.flatMap(TempBasalRefusal.init(rawValue:))
        if outcome == .accepted, let result, result != 0 { outcome = refusal == nil ? .unconfirmed : .refused }
        await readBasalAfterTempRate()
        return TempBasalStart(outcome: outcome, refusal: outcome == .refused ? refusal : nil)
    }

    /// Stops the running temp rate (StopTempRate), then reads the basal again.
    public func stopTempBasal() async -> PumpWriteOutcome {
        guard mayWriteTempBasal else { return .notSent }
        tempRateWriteUnderway = true
        defer { tempRateWriteUnderway = false }
        let outcome = await signedWrite(StopTempRateRequest()) { ($0 as? StopTempRateResponse)?.status }
        await readBasalAfterTempRate()
        return outcome
    }

    /// After a temp rate write, waited on before the write returns: the basal's flags first, then, when they
    /// show a temp rate, its percent and end, so the temp rate is never judged against the flags from before the
    /// write. `tempRateReadBackAt` says when both came in, or nil when they didn't.
    private func readBasalAfterTempRate() async {
        tempRateReadBackAt = nil
        let flags = CurrentBasalStatusRequest()
        guard case .reply = await exchange(flags, priority: isSuspected(flags) ? .probe : .user) else { return }
        if case .tempRate = state.basalDeliveryState?.value {
            let rate = TempRateStatusRequest()
            guard case .reply = await exchange(rate, priority: isSuspected(rate) ? .probe : .user) else { return }
        }
        tempRateReadBackAt = state.basalDeliveryState?.receivedAt
    }
}
