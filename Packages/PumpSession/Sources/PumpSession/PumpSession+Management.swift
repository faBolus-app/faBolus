import Foundation
import TandemLink
import TandemMessages
import faBolusCore

extension PumpSession {
    /// Makes the pump beep and vibrate so the user can find it (Find My Pump: PlaySound, op 244), as Tandem's
    /// Mobi app does from its Paired Pump card. Only to a pump whose capabilities offer it; a t:slim gets
    /// nothing. No real Mobi is on record answering it. Not while a bolus goes, an extended bolus's later part
    /// included: an untested write waits while a bolus is followed, and the press would sit unanswered for hours.
    public func findMyPump() async -> PumpWriteOutcome {
        guard connectionCapabilities?.managementActions.contains(.findMyPump) == true, state.link.isConnected,
            !bolusUnderway
        else { return .notSent }
        return await signedWrite(FindMyPumpRequest()) { ($0 as? FindMyPumpResponse)?.status }
    }

    /// Unpairs: a pump whose capabilities say so is told to forget this phone first (DisconnectPump), as
    /// Tandem's Mobi app does, and the pump is forgotten here whatever it answers, or if it can't be reached:
    /// the user asked to be done with it. Returns how the DisconnectPump went, `.notSent` when none was sent.
    @discardableResult
    public func unpair() async -> PumpWriteOutcome {
        var outcome = PumpWriteOutcome.notSent
        if connectionCapabilities?.managementActions.contains(.unpairOnPump) == true, state.link.isConnected {
            outcome = await signedWrite(DisconnectPumpRequest(), deadline: Self.unpairWait) {
                ($0 as? DisconnectPumpResponse)?.status
            }
        }
        await forgetPairing()
        return outcome
    }

    /// How long an unpair waits for the pump's answer before forgetting it anyway: the answer changes nothing.
    static let unpairWait: TimeInterval = 10

    /// A request TandemKit builds only from values in its own ranges (nil otherwise). faBolus checks every value
    /// first, so a nil here means faBolus's range and TandemKit's disagree: the write fails closed, nothing is sent,
    /// and the log says which request it was.
    func built<Request>(_ request: Request?, _ name: StaticString) -> Request? {
        if request == nil {
            sessionLog.error("\(String(describing: name), privacy: .public) not built from its values; not sent")
        }
        return request
    }

    /// Sends one signed management write with the grant its own risk needs, after reading the pump's clock
    /// (a signed request is checked against it), and reads its status: 0 is the pump taking it.
    func signedWrite(
        _ request: any TandemMessages.Message, deadline: TimeInterval? = nil,
        status: (any TandemMessages.Message) -> Int?
    ) async -> PumpWriteOutcome {
        _ = await exchange(TimeSinceResetRequest(), priority: .user, deadline: deadline)
        return Self.writeOutcome(
            await exchange(request, allowing: request.operationRisk, priority: .user, deadline: deadline),
            status: status)
    }

    static func writeOutcome(
        _ result: RequestResult, status: (any TandemMessages.Message) -> Int?
    ) -> PumpWriteOutcome {
        switch result {
        case .reply(let reply): return status(reply.message) == 0 ? .accepted : .refused
        // The undefined code (0) says nothing definite.
        case .pumpError(let error): return error.errorCodeId == 0 ? .unconfirmed : .refused
        case .notSent: return .notSent
        case .unknown: return .unconfirmed
        }
    }
}
