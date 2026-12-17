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
        case .cartridgeNotInstalled: return "Cartridge Not Installed"
        case .tubingNotFilled: return "Tubing Not Filled"
        }
    }

    public var message: String {
        switch self {
        case .cartridgeNotInstalled:
            return "In order to resume insulin, a new cartridge must be installed and filled with insulin."
        case .tubingNotFilled: return "In order to resume insulin, cartridge tubing must be filled with insulin."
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

    /// The fill to send, milliunits, or nil outside the range.
    public static func milliunits(_ units: Double) -> Int? {
        guard range.contains(units) else { return nil }
        return Int((units * 1000).rounded())
    }
}

/// The words for stopping and resuming insulin and loading a cartridge, Tandem's Mobi app's.
public enum PumpTherapyCopy {
    public static let stopInsulin = "Stop Insulin"
    public static let stopInsulinMessage = "This will stop all insulin deliveries.\n\nStop all deliveries now?"
    public static let resumeInsulin = "Resume Insulin"
    public static let resumeInsulinMessage = "This will resume all deliveries.\n\nResume insulin now?"
    public static let stopped = "All deliveries have been stopped."
    public static let notStopped = "Unable to suspend delivery."
    public static let resumed = "Insulin has been resumed."
    public static let resumedTestBG = "Insulin has been resumed.\nTest BG in 1–2 hours."
    public static let notResumed = "Unable to resume insulin!"
    public static let testBG = "Test BG in 1–2 hours."

    public static let loadCartridge = "Load Cartridge"
    public static let changeCartridge = "Change Cartridge"
    public static let fillTubing = "Fill Tubing"
    public static let fillCannula = "Fill Cannula"
    public static let completed = "Completed"
    public static let tapToStart = "Tap to Start"

    public static func stopToContinue(_ step: String) -> String {
        switch step {
        case changeCartridge:
            return "In order to change a cartridge, all insulin deliveries will be stopped.\n\nContinue?"
        case fillTubing: return "In order to fill your tubing, all insulin deliveries will be stopped.\n\nContinue?"
        default: return "In order to fill your cannula, all insulin deliveries will be stopped.\n\nContinue?"
        }
    }

    public static let disconnectTitle = "Disconnect Infusion Set"
    public static let disconnectBody =
        "Make sure the infusion set is disconnected from your body and have a filled cartridge ready."
    public static let preparing = "Preparing for Cartridge"
    public static let removeInstallTitle = "Remove and Install Cartridge"
    public static let removeInstallBody = "Twist to remove the cartridge, then install a filled cartridge."
    public static let detecting = "Detecting Insulin"
    public static let cartridgeChanged = "Cartridge Changed"
    public static let connectTubingTitle = "Connect Tubing to Cartridge"
    public static let connectTubingBody = "Securely connect the tubing to your cartridge."
    public static let disconnectedQuestion = "Is the infusion set disconnected from your body?"
    public static let pressAndHold =
        "Press and hold the pump button to fill the infusion set with insulin.\n\n When you see drops at the end of "
        + "the tubing, release the pump button."
    public static let filling = "Filling…"
    public static let fillingBody = "When you see drops at the end of the tubing, release the pump button."
    public static let fillingStopped = "Filling Stopped"
    public static let seeDrops = "Do you see drops of insulin at the end of the tubing?"
    public static let insertSetTitle = "Insert New Infusion Set"
    public static let insertSetBody = "Insert a new infusion set and connect to the filled tubing."
    public static let cannulaAmount = "Enter the fill amount for your cannula."
    public static let fillAmount = "Fill Amount"
    public static let cannulaFilled = "Cannula Filled"
    public static let mayFillCannula = "You may now fill your cannula or resume insulin."
    public static let cannulaFilledResume = "Cannula filled. You may now resume insulin."
    public static let stepFailed = "Something went wrong, please try again."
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

    /// The modal's title and text, in Tandem's words.
    public var title: String {
        switch self {
        case .primeLimit: return "Release the Pump Button"
        case .incompleteTubing: return "Incomplete Fill Tubing"
        }
    }

    public var message: String {
        switch self {
        case .primeLimit:
            return "Filling has been paused so you can check for drops.\n\nThe fill process may pause again before "
                + "drops appear."
        case .incompleteTubing: return "The fill tubing process has not been completed."
        }
    }
}
