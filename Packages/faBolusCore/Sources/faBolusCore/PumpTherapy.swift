import Foundation

/// Why resuming insulin is refused before anything is sent, as Tandem's Mobi app refuses it from the pump's
/// status (PumpStatus bits 14 and 15). Its other refusals (no profile, the battery, temperature, a stuck
/// button, an invalid date) come from alarm bits whose numbering faBolus can't confirm, so those are left to
/// the pump, which refuses the resume itself.
public enum ResumeRefusal: Sendable, Hashable {
    case cartridgeNotInstalled
    case tubingNotFilled

    public var title: String {
        switch self {
        case .cartridgeNotInstalled: return "No cartridge"
        case .tubingNotFilled: return "Tubing not primed"
        }
    }

    public var message: String {
        switch self {
        case .cartridgeNotInstalled:
            return "Put in a new cartridge filled with insulin before insulin can restart."
        case .tubingNotFilled: return "Prime the cartridge's tubing with insulin before insulin can restart."
        }
    }
}

/// What the pump reports while a cartridge is changed or filled, from its control-stream messages, as Tandem's
/// Mobi app follows them.
public enum CartridgeProgress: Sendable, Hashable {
    /// The pump is ready for the old cartridge to come out (stream 225, state 2).
    case readyForCartridge
    /// How far the new cartridge's detection has got (stream 227, percent; 100 is done).
    case cartridgeDetected(percent: Int)
    /// The pump button is held and the tubing filling (stream 229, 1), or let go (0).
    case tubingFilling(Bool)
    /// The cannula is filled (stream 231, state 2).
    case cannulaFilled
}

/// The cannula fill Tandem's Mobi app offers: 0.1 to 1.0 U, 0.3 U unless the pump's own setting says otherwise.
public enum CannulaFill {
    public static let range: ClosedRange<Double> = 0.1...1.0
    public static let defaultUnits = 0.3

    /// The fill to send, milliunits, or nil outside the range. The range is checked on the rounded amount: stepping
    /// by 0.1 from 0.3 lands a hair under 0.1, which is still the smallest fill the screen offers.
    public static func milliunits(_ units: Double) -> Int? {
        guard units.isFinite, abs(units) < 1000 else { return nil }
        let milliunits = Int((units * 1000).rounded())
        return (100...1000).contains(milliunits) ? milliunits : nil
    }
}

/// The words for stopping and resuming insulin and loading a cartridge: the steps and warnings Tandem's Mobi app
/// gives, in faBolus's own words.
public enum PumpTherapyCopy {
    public static let stopInsulin = "Stop insulin delivery"
    public static let stopInsulinMessage =
        "Every insulin delivery stops until you restart it.\n\nStop insulin delivery now?"
    public static let resumeInsulin = "Restart insulin delivery"
    public static let resumeInsulinMessage =
        "The pump goes back to delivering insulin.\n\nRestart insulin delivery now?"
    public static let stopped = "Insulin is stopped."
    public static let notStopped = "The pump didn't stop insulin."
    public static let resumed = "Insulin has restarted."
    public static let resumedTestBG = "Insulin has restarted.\nCheck your glucose in 1 to 2 hours."
    public static let notResumed = "The pump didn't restart insulin."
    public static let testBG = "Check your glucose in 1 to 2 hours."

    public static let loadCartridge = "Cartridge and priming"
    public static let changeCartridge = "Replace the cartridge"
    public static let fillTubing = "Prime the tubing"
    public static let fillCannula = "Prime the cannula"
    public static let start = "Start"

    public static func stopToContinue(_ step: String) -> String {
        switch step {
        case changeCartridge:
            return "Insulin has to stop before the cartridge is replaced.\n\nStop it and go on?"
        case fillTubing: return "Insulin has to stop before the tubing is primed.\n\nStop it and go on?"
        default: return "Insulin has to stop before the cannula is primed.\n\nStop it and go on?"
        }
    }

    public static let disconnectTitle = "Take off the infusion set"
    public static let disconnectBody =
        "Disconnect the infusion set from your body first, and have a new cartridge filled and ready."
    public static let preparing = "Getting the pump ready…"
    public static let removeInstallTitle = "Swap the cartridge"
    public static let removeInstallBody = "Turn the old cartridge to take it out, then put the filled one in."
    public static let detecting = "Checking the new cartridge…"
    public static let cartridgeChanged = "New cartridge in"
    public static let connectTubingTitle = "Attach the tubing"
    public static let connectTubingBody = "Connect the tubing firmly to the new cartridge."
    public static let disconnectedQuestion = "Is the infusion set off your body?"
    public static let pressAndHold =
        "Hold down the pump's button to push insulin through the tubing.\n\nLet go as soon as insulin drips from "
        + "the end."
    public static let filling = "Priming…"
    public static let fillingBody = "Let go of the pump's button once insulin drips from the end of the tubing."
    public static let fillingStopped = "Priming paused"
    public static let seeDrops = "Is insulin dripping from the end of the tubing?"
    public static let insertSetTitle = "Put on a new infusion set"
    public static let insertSetBody = "Insert the new infusion set and connect it to the primed tubing."
    public static let cannulaAmount = "How much insulin primes the cannula?"
    public static let fillAmount = "Amount"
    public static let cannulaFilled = "Cannula primed"
    public static let mayFillCannula = "Tubing primed. Next, prime the cannula or restart insulin."
    public static let cannulaFilledResume = "Cannula primed. You can restart insulin now."
    public static let stepFailed = "That didn't work. Try again."
    /// A stop, restart or step whose answer didn't come: it may have been done.
    public static let unconfirmed =
        "The pump's answer didn't arrive, so it isn't known yet whether it did this. Check the pump's state before "
        + "doing it again."
    public static let checkPump = "Check the pump"
    public static let stepNotKnown =
        "The pump didn't say where it is. If you aren't sure the step was done, don't repeat it: open this again "
        + "later to carry on from where the pump is."
    public static let cannulaNotKnown =
        "It isn't known whether the cannula primed. Don't prime it again unless you're sure it didn't."
    public static let insulinNotRead = "Insulin delivery hasn't been read recently."
    public static let leaveTitle = "Leave this step?"
    public static let leaveBody =
        "The pump stays where this leaves it, with insulin stopped. Open this again to carry on from there."
    public static let leave = "Leave"
}

/// The two pump alerts Tandem's Mobi app answers with a modal during a tubing fill, each acknowledged by its OK:
/// an ordinary alert dismissal of the alert's id.
public enum FillAlert: Sendable, Hashable, CaseIterable {
    /// The pump paused the fill so the user can check for drops (AlertStatus bit 49).
    case primeLimit
    /// A tubing fill was started and not completed (AlertStatus bit 14).
    case incompleteTubing

    /// The alert's id among the pump's alerts.
    public var alertId: Int {
        switch self {
        case .primeLimit: return 49
        case .incompleteTubing: return 14
        }
    }

    /// Which fill alert `alert` is, or nil for any other.
    public init?(_ alert: PumpAlert) {
        guard alert.kind == .alert, !alert.isMalfunction,
            let match = Self.allCases.first(where: { $0.alertId == alert.id })
        else { return nil }
        self = match
    }

    /// The modal's title and text: what Tandem's app says, in faBolus's own words.
    public var title: String {
        switch self {
        case .primeLimit: return "Let go of the button"
        case .incompleteTubing: return "Tubing not finished"
        }
    }

    public var message: String {
        switch self {
        case .primeLimit:
            return "The pump paused priming so you can look for insulin at the end of the tubing.\n\nIt may pause "
                + "again before insulin appears."
        case .incompleteTubing: return "Priming the tubing was started but not finished."
        }
    }
}

/// Where a pump is in a cartridge procedure, from its LoadStatus: the load state, and for a tubing fill the fill's
/// status. Tandem's Mobi app carries a procedure left part way on from here: a change under way at swapping the
/// cartridge, a loaded cartridge at attaching the tubing, a tubing fill at its button (let go: "is insulin
/// dripping?"). Its other states start the procedure from the beginning.
public enum LoadProcedure: Sendable, Hashable {
    case changingCartridge
    case cartridgeLoaded
    case fillingTubing(stopped: Bool)
    case none

    /// From LoadStatus's load state (0 change cartridge, 1 load cartridge, 2 prime tubing, in Tandem's Mobi app's
    /// numbering) and fill status (0 stopped).
    public init(loadState: Int, primeStatus: Int) {
        switch loadState {
        case 0: self = .changingCartridge
        case 1: self = .cartridgeLoaded
        case 2: self = .fillingTubing(stopped: primeStatus == 0)
        default: self = .none
        }
    }
}
