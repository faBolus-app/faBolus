import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    private var managesTempBasal: Bool {
        connectionCapabilities?.managementActions.contains(.tempBasal) == true && state.link.isConnected
    }

    /// Starts a temp rate of `percent` for `minutes` (SetTempRate), as Tandem's Mobi app's Temp Rate screen does.
    /// It counts as started only when the pump's reply says so twice over: its status and its result (byte 3),
    /// which Tandem's app doesn't look at. Either way the basal is read again, so the screen shows what the pump
    /// is doing rather than what was asked.
    public func setTempBasal(percent: Int, minutes: Int) async -> TempBasalStart {
        guard managesTempBasal, TempBasal.canStart(percent: percent, minutes: minutes),
            let request = try? SetTempRateRequest(minutes: minutes, percent: percent)
        else { return TempBasalStart(outcome: .notSent) }
        var refusal: TempBasalRefusal?
        var refusedByResult = false
        var outcome = await signedWrite(request) { message in
            guard let reply = message as? SetTempRateResponse else { return nil }
            // The result Tandem's Mobi app names, which it never looks at: 0 set, 1 bad values, 2 the pump can't
            // now, 3 one running (-1 when the reply is too short to say).
            if reply.temporaryBasalType != 0 {
                refusedByResult = true
                refusal = TempBasalRefusal(rawValue: reply.temporaryBasalType)
            }
            return reply.status
        }
        if outcome == .accepted && refusedByResult { outcome = .refused }
        readBasalAfterTempRate()
        return TempBasalStart(outcome: outcome, refusal: refusal)
    }

    /// Stops the running temp rate (StopTempRate), then reads the basal again.
    public func stopTempBasal() async -> PumpWriteOutcome {
        guard managesTempBasal else { return .notSent }
        let outcome = await signedWrite(StopTempRateRequest()) { ($0 as? StopTempRateResponse)?.status }
        readBasalAfterTempRate()
        return outcome
    }

    /// The reads Tandem's Mobi app makes after a temp rate write: the temp rate's status, and the basal's flags
    /// it keys the temp rate on.
    private func readBasalAfterTempRate() {
        let reads: [any TandemMessages.Message] = [TempRateStatusRequest(), CurrentBasalStatusRequest()]
        for read in reads where !queue.contains(where: { MessageKey($0.message) == MessageKey(read) }) {
            enqueue([read], priority: .status)
        }
    }
}
