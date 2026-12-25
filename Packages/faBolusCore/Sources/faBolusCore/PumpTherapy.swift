import Foundation

/// Why resuming insulin is refused before anything is sent, from the pump's status (PumpStatus bits 14 and
/// 15). Other reasons to refuse (no profile, the battery, temperature, a stuck button, an invalid date) come
/// from alarm bits whose numbering faBolus can't confirm, so those are left to the pump, which refuses the
/// resume itself.
public enum ResumeRefusal: Sendable, Hashable {
    case cartridgeNotInstalled
    case tubingNotFilled

    public var message: String {
        switch self {
        case .cartridgeNotInstalled:
            return "Put in a filled cartridge before insulin can resume."
        case .tubingNotFilled: return "Fill the tubing before insulin can resume."
        }
    }
}

/// What the pump reports while a cartridge is changed or filled, from its control-stream messages.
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

/// The cannula fill offered: 0.1 to 1.0 U, 0.3 U unless the pump's own setting says otherwise.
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

/// The words for stopping and resuming insulin and changing a cartridge: the steps and warnings. One word each:
/// insulin is stopped and resumed, tubing and cannula are filled.
public enum PumpTherapyCopy {
    public static let stopInsulin = "Stop insulin"
    public static let stopInsulinQuestion = "Stop insulin?"
    public static let stopInsulinMessage = "All insulin stops until you resume it."
    public static let resumeInsulin = "Resume insulin"
    public static let resumeInsulinQuestion = "Resume insulin?"
    public static let resumeInsulinMessage = "The pump goes back to delivering insulin."
    public static let insulinIsStopped = "Insulin is stopped"
    public static let stopped = "Insulin is stopped."
    public static let notStopped = "The pump didn't stop insulin."
    public static let resumed = "Insulin has resumed."
    public static let resumedTestBG = "Insulin has resumed.\nCheck your glucose in 1 to 2 hours."
    public static let notResumed = "The pump didn't resume insulin."
    public static let testBG = "Check your glucose in 1 to 2 hours."
    public static let insulinNotRead = "Insulin delivery hasn't been read recently."

    public static let changeTitle = "Change cartridge"
    public static let changeCartridge = "Change the cartridge"
    public static let fillTubing = "Fill the tubing"
    public static let fillCannula = "Fill the cannula"
    public static let haveReady = "Have a filled cartridge and a new infusion set ready."
    public static let oneStepOnly = "One step only"
    public static let start = "Start"

    public static let stopStepBody = "All insulin stops until you resume it in the last step."
    /// Before one step on its own, while insulin is going.
    public static let stopToContinue = "Insulin has to stop for this step. It stays stopped until you resume it."

    public static let disconnectTitle = "Take off the infusion set"
    public static let disconnectBody = "Have a new cartridge filled and ready."
    public static let preparing = "Getting the pump ready…"
    public static let removeInstallTitle = "Swap the cartridge"
    public static let removeInstallBody = "Turn the old cartridge to take it out, then put the filled one in."
    public static let newCartridgeIn = "The new cartridge is in"
    public static let detecting = "Checking the new cartridge…"
    public static let cartridgeChanged = "Cartridge changed"
    public static let connectTubingBody = "Connect the tubing firmly to the new cartridge."
    /// Both a cartridge change and a tubing fill can push insulin through a set that is still on.
    public static let setOffWarning = "Check that the infusion set is off your body."
    public static let setIsOff = "It’s off my body"
    public static let pressAndHold = "Hold down the pump’s button. Let go after three drops of insulin."
    public static let waitingForButton = "Waiting for the pump’s button"
    public static let filling = "Filling…"
    public static let fillingBody = "Let go of the pump’s button after three drops of insulin."
    public static let seeDrops = "The pump paused. Is insulin dripping from the end of the tubing?"
    public static let dripping = "Insulin is dripping"
    public static let notDripping = "Not yet, keep filling"
    public static let tubingFilled = "Tubing filled"
    /// The cannula fill goes into the body, so the new set has to be on before it. Some sets come with the tubing on.
    public static let setOnWarning = "Put on the new infusion set first. Connect the tubing if it’s separate."
    public static let steelNeedle = "A steel needle set has no cannula. Skip this step."
    public static let fillAmount = "Amount"
    public static func setIsOn(_ units: Double) -> String { String(format: "Set is on, fill %.1f U", units) }
    public static let skipStep = "Skip this step"
    /// Under the two drawings of putting on a set, which name the kinds.
    public static let separateTubing = "Tubing separate"
    public static let joinedTubing = "Tubing already on"
    public static let cannulaFilled = "Cannula filled"
    public static let stillStopped = "Insulin is still stopped."
    public static let leaveStopped = "Leave insulin stopped"
    public static let stepFailed = "That didn't work. Try again."
    /// A stop, resume or step whose answer didn't come: it may have been done.
    public static let unconfirmed =
        "The pump's answer didn't arrive, so it isn't known yet whether it did this. Check the pump's state before "
        + "doing it again."
    public static let checkPump = "Check the pump"
    public static let stepNotKnown =
        "The pump didn't say where it is. If you aren't sure the step was done, don't repeat it: open this again "
        + "later to carry on from where the pump is."
    public static let cannulaNotKnown =
        "It isn't known whether the cannula filled. Don't fill it again unless you're sure it didn't."
    public static let leaveTitle = "Leave this step?"
    public static let leaveBody =
        "The pump stays where this leaves it, with insulin stopped. Open this again to carry on from there."
    /// Leaving between two parts: the pump doesn't say that it is there, so opening this again starts from the first.
    public static func leaveBefore(_ part: String?) -> String {
        "Insulin stays stopped." + (part.map { " Later, choose “\($0)” under “\(oneStepOnly)” to carry on." } ?? "")
    }
    public static let leave = "Leave"
    public static let stay = "Stay"
    /// Leaving the cartridge page while the pump can't say whether insulin runs.
    public static let leaveUnread = "faBolus can’t tell whether insulin is stopped. Check it once the pump connects."
}

/// The two pump alerts answered with a modal during a tubing fill, each acknowledged by its OK: an ordinary alert
/// dismissal of the alert's id.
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

    /// The modal's title and text.
    public var title: String {
        switch self {
        case .primeLimit: return "Let go of the button"
        case .incompleteTubing: return "Tubing not finished"
        }
    }

    public var message: String {
        switch self {
        case .primeLimit:
            return "The pump paused so you can look for insulin at the end of the tubing. It may pause again before "
                + "insulin appears."
        case .incompleteTubing: return "Filling the tubing was started but not finished."
        }
    }
}

/// Where a pump is in a cartridge procedure, from its LoadStatus: the load state, and for a tubing fill the fill's
/// status. A procedure left part way carries on from here: a change under way at swapping the cartridge, a loaded
/// cartridge at attaching the tubing, a tubing fill at its button (let go: "is insulin dripping?"). Any other state
/// starts the procedure from the beginning.
public enum LoadProcedure: Sendable, Hashable {
    case changingCartridge
    case cartridgeLoaded
    case fillingTubing(stopped: Bool)
    case none

    /// From LoadStatus's load state (0 change cartridge, 1 load cartridge, 2 prime tubing; the numbering isn't
    /// confirmed on a Mobi) and fill status (0 stopped).
    public init(loadState: Int, primeStatus: Int) {
        switch loadState {
        case 0: self = .changingCartridge
        case 1: self = .cartridgeLoaded
        case 2: self = .fillingTubing(stopped: primeStatus == 0)
        default: self = .none
        }
    }
}
