import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// A temp rate may be written now: a pump managed that way, connected, no other temp rate write out, and no
    /// bolus going or being prepared. An untested write waits while a bolus is followed (an extended bolus's
    /// later part included), so a press then would sit unanswered for hours and change the basal long after.
    /// Nor while a profile write is out: the percent was checked against the basal of before it.
    var mayWriteTempBasal: Bool {
        connectionCapabilities?.managementActions.contains(.tempBasal) == true && state.link.isConnected
            && !tempRateWriteUnderway && !profileWriteUnderway && !bolusUnderway && preparingDose == 0
    }

    /// Starts a temp rate of `percent` for `minutes` (SetTempRate), as Tandem's Mobi app's Temp Rate screen does.
    /// It counts as started only when the pump's reply says so twice over: its status and its result (byte 3),
    /// which Tandem's app doesn't look at. Only the result codes Tandem's app names (1 to 3) are refusals; a
    /// status 0 with no result or another one says nothing sure. Either way the basal is read again, so the
    /// screen shows what the pump is doing rather than what was asked.
    public func setTempBasal(percent: Int, minutes: Int) async -> TempBasalStart {
        guard mayWriteTempBasal, TempBasal.canStart(percent: percent, minutes: minutes),
            let request = built(try? SetTempRateRequest(minutes: minutes, percent: percent), "SetTempRateRequest")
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
        await readBasalAfterTempRate(outcome)
        return TempBasalStart(outcome: outcome, refusal: outcome == .refused ? refusal : nil)
    }

    /// Stops the running temp rate (StopTempRate), then reads the basal again.
    public func stopTempBasal() async -> PumpWriteOutcome {
        guard mayWriteTempBasal else { return .notSent }
        tempRateWriteUnderway = true
        defer { tempRateWriteUnderway = false }
        let outcome = await signedWrite(StopTempRateRequest()) { ($0 as? StopTempRateResponse)?.status }
        await readBasalAfterTempRate(outcome)
        return outcome
    }

    /// After a temp rate write, waited on before the write returns: the basal's flags first, then, when they
    /// show a temp rate, its percent and end, so the temp rate is never judged against the flags from before the
    /// write. `tempRateReadBackAt` says when both came in, or nil when they didn't. Nothing is read after a write
    /// that wasn't sent, and each read waits for its turn no longer than a management write does: one held
    /// behind a bolus that started meanwhile would otherwise keep the write out, and the next one closed, for
    /// as long as that bolus runs. The routine reads bring the basal in then.
    private func readBasalAfterTempRate(_ outcome: PumpWriteOutcome) async {
        tempRateReadBackAt = nil
        guard outcome != .notSent else { return }
        let flags = CurrentBasalStatusRequest()
        guard case .reply = await readBack(flags) else { return }
        if case .tempRate = state.basalDeliveryState?.value {
            guard case .reply = await readBack(TempRateStatusRequest()) else { return }
        }
        tempRateReadBackAt = state.basalDeliveryState?.receivedAt
    }

    private func readBack(_ read: any TandemMessages.Message) async -> RequestResult {
        await exchange(read, priority: isSuspected(read) ? .probe : .user, longestWait: Self.managementWriteWait)
    }
}
