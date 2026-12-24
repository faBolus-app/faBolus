import Foundation
import PumpSession
import faBolusCore

/// The bolus result banner for each `BolusOutcome`. An unknown outcome is never called failed.
public struct BolusBanner: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case inProgress, success, warning }
    public let kind: Kind
    public let title: String
    public let message: String

    public static let unknownMessage = PumpWording.ownScreen.unknownOutcome

    /// The banner, in `wording`'s words for the pump.
    public static func make(
        _ outcome: BolusOutcome, requestedUnits: Double?, wording: PumpWording = .ownScreen
    ) -> BolusBanner {
        let requested = requestedUnits.map { formatUnits($0) }
        switch outcome {
        case .requested, .accepted:
            return BolusBanner(kind: .inProgress, title: "Starting bolus", message: requested ?? "")
        case .delivering:
            return BolusBanner(
                kind: .inProgress, title: "Delivering", message: requested.map { "\($0) requested" } ?? "")
        case .delivered(let units):
            return BolusBanner(kind: .success, title: "Bolus delivered", message: "\(formatUnits(units)) delivered")
        case .stopped(let delivered, let req):
            return BolusBanner(
                kind: .warning, title: "Bolus stopped",
                message: "\(String(format: "%.2f", delivered)) of \(formatUnits(req)) delivered")
        case .refused(let reason), .failed(let reason):
            return BolusBanner(kind: .warning, title: "Bolus not delivered", message: reason)
        case .unknown:
            return BolusBanner(kind: .warning, title: "Bolus outcome unknown", message: wording.unknownOutcome)
        }
    }
}

/// What the phone offers for clearing a pump alert, from the one per-alert `remoteClear` value the
/// session sets, and what it says after an attempt.
public enum AlertClearOffer: Sendable, Equatable {
    /// This pump has accepted a clear: "Clear".
    case clear
    /// Not known yet for this pump: a secondary "Try clearing from phone".
    case tryFromPhone
    /// Clear it on the pump; no button.
    case clearOnPump

    public init(_ alert: PumpAlert) {
        switch alert.remoteClear {
        case .available: self = .clear
        case .tryable: self = .tryFromPhone
        case .unavailable: self = .clearOnPump
        }
    }

    public static let clearOnPumpText = PumpWording.ownScreen.clearOnPump
    public static let notClearedText = PumpWording.ownScreen.notCleared

    /// What the phone says after trying to clear, in `wording`'s words; `nil` once it's cleared.
    public static func message(after outcome: DismissOutcome, wording: PumpWording = .ownScreen) -> String? {
        switch outcome {
        case .cleared: return nil
        case .notCleared, .unsupported: return wording.notCleared
        case .refused: return wording.clearRefused
        case .unconfirmed: return wording.clearUnanswered
        }
    }
}

/// What the phone says about the pump link, a refused delivery or a cancel.
public enum PumpMessages {
    /// What the phone says about a link failure, in `wording`'s words for the pump.
    public static func text(_ failure: PumpLinkFailure, wording: PumpWording = .ownScreen) -> String {
        switch failure {
        case .pairingRejected: return wording.pairingRejected
        case .pairingDropped: return wording.pairingDropped
        case .unsupportedModel(let model): return PumpWording.unsupportedModel(model)
        case .identityMismatch:
            return
                "A different pump answered under this pairing, so faBolus disconnected. Forget the pump and pair again."
        case .pumpNotFound: return "No pump found. Put the pump in pairing mode and keep it close to the phone."
        case .modelNumberMismatch(let model): return PumpWording.modelNumberMismatch(model)
        case .unsupportedAPI(let model, let api): return PumpWording.unsupportedAPI(model, api)
        case .pairingSchemeNotAllowed(let model): return PumpWording.pairingSchemeNotAllowed(model)
        }
    }

    public static func text(_ reason: PumpDisconnectReason) -> String {
        switch reason {
        case .requested: return "Disconnected."
        case .bluetoothUnavailable: return "Bluetooth is off or not allowed for faBolus."
        case .linkLost: return "The pump's Bluetooth link dropped. faBolus reconnects by itself."
        case .authenticationFailed: return "The pump didn't accept the pairing. faBolus tries again."
        case .afterUnsupportedRequest: return "The pump dropped the link after an unsupported request. Reconnecting."
        }
    }

    /// What the phone says about a refused delivery, in `wording`'s words for the pump.
    public static func text(_ refusal: DeliveryRefusal, wording: PumpWording = .ownScreen) -> String {
        switch refusal {
        case .notConnected: return "The pump isn't connected."
        case .pumpNotTrusted: return PumpWording.notThePairedPump() + ", so nothing was sent."
        case .blocked(let block): return block.userMessage(wording)
        case .requestIdReused: return "This request was already used for a different dose. Start again."
        case .notRecorded: return "The bolus couldn't be recorded on this phone, so it wasn't sent."
        case .invalidDose: return "The pump can't take that dose."
        case .extendedNotOffered: return "This pump doesn't take an extended bolus."
        case .outdated: return PumpSession.watchRefused(.outdated)
        case .pumpBusy: return "Another change to the pump is under way, so nothing was sent. Try again in a moment."
        }
    }

    /// Shown from the tap until the cancel's answer, which normally comes within a second or two.
    public static let cancelSent = "Cancelling…"
    /// Shown once the cancel has waited `cancelSlowAfter` with no answer: the pump answers one request at a
    /// time, so a cancel can wait up to a minute behind a request the pump hasn't answered.
    public static let cancelSlow = PumpWording.ownScreen.cancelSlow
    public static let cancelSlowAfter: Duration = .seconds(5)

    /// What the phone says about a cancel, in `wording`'s words for the pump.
    public static func text(_ result: CancelResult, wording: PumpWording = .ownScreen) -> String {
        switch result {
        case .cancelled: return "Bolus cancelled."
        case .stoppedBeforeStart: return "Stopped before anything was delivered."
        case .notCancelled: return wording.notCancelled
        case .noBolus: return "The pump has no bolus in progress."
        case .notConnected: return wording.cancelNotConnected
        case .unconfirmed: return wording.cancelUnconfirmed
        }
    }
}
