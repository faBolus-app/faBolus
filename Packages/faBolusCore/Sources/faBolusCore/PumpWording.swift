import Foundation

/// Every phrase that sends the user to the pump to check, clear, cancel, confirm or pair, chosen from the
/// pump's capabilities rather than its model. A pump with its own screen gets the t:slim's words. A pump
/// whose display is the phone can't be checked on the pump, so its words point back to faBolus; they are
/// placeholders until such a pump connects, and never say what its button does.
public struct PumpWording: Sendable, Hashable {
    private let ownScreen: Bool

    public init(_ capabilities: PumpCapabilities) {
        switch capabilities.controls {
        // Before a pump is identified the words stay the generic ones, which name no screen.
        case .ownScreen, .unidentified: ownScreen = true
        case .phoneIsDisplay: ownScreen = false
        }
    }

    /// The words for a pump with its own screen and buttons: the t:slim's. Used where no pump is at hand and
    /// nothing says which kind it is (the saved status snapshot), and for what only a t:slim reaches (a remote's
    /// bolus).
    public static let ownScreen = PumpWording(.tslimX2)

    private func pick(_ screen: String, phone: String) -> String { ownScreen ? screen : phone }

    // MARK: - An unknown bolus outcome

    /// The bolus banner and notification for an unknown outcome.
    public var unknownOutcome: String {
        pick(
            "Bolus sent but outcome is unknown — verify on the pump before retrying.",
            phone: "Bolus sent but outcome is unknown — check the pump's last bolus in faBolus before retrying.")
    }

    /// The same, as a remote shows it.
    public var unknownOutcomeOnRemote: String {
        pick(
            "Bolus sent but outcome is unknown — check the pump before dosing again.",
            phone: "Bolus sent but outcome is unknown — check the pump's last bolus in faBolus before dosing again.")
    }

    /// What to do about a bolus whose outcome isn't confirmed.
    public var checkBeforeDosingAgain: String {
        pick(
            "Check the pump before dosing again.",
            phone: "Check the pump's last bolus in faBolus before dosing again.")
    }

    /// How an unknown outcome's block lifts.
    public var unknownOutcomeBlock: String {
        pick(
            "The last bolus's outcome isn't confirmed yet. Bolusing resumes once the app reads it from the pump's "
                + "history, or once you check the pump and confirm.",
            phone: "The last bolus's outcome isn't confirmed yet. Bolusing resumes once faBolus reads it from the "
                + "pump, or once you review the pump's last bolus in faBolus and clear it.")
    }

    /// The ledger can't be read.
    public var ledgerUnreadable: String {
        pick(
            "Delivery is locked: the safety ledger is unreadable. Check the pump/t:connect for any unconfirmed "
                + "bolus before dosing again.",
            phone: "Delivery is locked: the safety ledger is unreadable. Check the pump's recent boluses before "
                + "dosing again.")
    }

    /// The ledger can't be read, as a notification says it.
    public var ledgerUnreadableNotification: String {
        pick(
            "A previous bolus can’t be reconciled — the safety record is unreadable. Verify on the pump/t:connect "
                + "before dosing again.",
            phone: "A previous bolus can’t be reconciled — the safety record is unreadable. Check the pump's recent "
                + "boluses in faBolus before dosing again.")
    }

    /// An outcome couldn't be written to the ledger.
    public var outcomeNotSaved: String {
        pick(
            "Delivery is locked: the last bolus outcome could not be saved. Check the pump/t:connect; delivery "
                + "resumes once the safety ledger is written.",
            phone: "Delivery is locked: the last bolus outcome could not be saved. Delivery resumes once the "
                + "safety ledger is written.")
    }

    /// Erasing data waits for a bolus in flight or unresolved.
    public var eraseRefusal: String {
        pick(
            "A bolus is in progress or its outcome is unknown. Resolve it (check the pump, then confirm in faBolus) "
                + "before deleting data.",
            phone: "A bolus is in progress or its outcome is unknown. Resolve it in faBolus before deleting data.")
    }

    /// A dose refused because the pump may have started another bolus meanwhile.
    public var checkLastBolusThenReview: String {
        pick(
            "Check the pump's last bolus, then review the dose again.",
            phone: "Check the pump's last bolus in faBolus, then review the dose again.")
    }

    /// A remote's request ID reused for another bolus.
    public var requestIdReusedOnRemote: String {
        pick(
            "This request's ID was already used for another bolus, so this one wasn't sent — check the pump and "
                + "the phone before dosing again.",
            phone: "This request's ID was already used for another bolus, so this one wasn't sent — check the "
                + "pump's last bolus on the phone before dosing again.")
    }

    /// A remote's request while the bolus record can't be read.
    public var ledgerUnreadableOnRemote: String {
        pick(
            "The phone can't read its bolus record, so it can't tell whether this request was delivered — check "
                + "the pump and the phone before dosing again.",
            phone: "The phone can't read its bolus record, so it can't tell whether this request was delivered — "
                + "check the pump's last bolus on the phone before dosing again.")
    }

    /// The button that confirms an unknown outcome was checked.
    public var checkedThePump: String { pick("I checked the pump", phone: "Review the last bolus") }

    /// Its confirmation, for one bolus.
    public var checkedThisBolusQuestion: String {
        pick(
            "Did you check the pump's history for this bolus?",
            phone: "Did you check the pump's last bolus for this bolus?")
    }

    /// Its confirmation, when the ledger couldn't be read.
    public var checkedEveryBolusQuestion: String {
        pick(
            "Did you check the pump's history for every recent bolus?",
            phone: "Start a new bolus record?")
    }

    /// What that confirmation explains. A pump with no screen can't be checked by the user, so faBolus reads it
    /// itself first (`AppModel.confirmUnreadableRecordOnPump`).
    public var unreadableRecordExplanation: String {
        pick(
            "faBolus can't read its record of recent boluses, so it doesn't know whether one is unconfirmed. "
                + "Confirming starts a new record and lets you bolus again.",
            phone: "faBolus can't read its record of recent boluses, so it doesn't know whether one is unconfirmed. "
                + "It reads the pump first and starts a new record only if no bolus is running. Then you can bolus "
                + "again.")
    }

    /// The confirmation's yes.
    public var yesCheckedThePump: String { pick("Yes, I checked the pump", phone: "Clear and allow bolusing") }

    /// Clearing an unknown outcome in the app, for a pump with no screen: what the user is asked to look at
    /// before they clear it. `nil` for a pump with its own screen, which is checked there.
    public var clearInAppExplanation: String? {
        guard !ownScreen else { return nil }
        return "faBolus couldn't tell from the pump whether this bolus went in. Compare it with the pump's last "
            + "bolus and active insulin below, read just now. Clearing lets you bolus again; the outcome stays "
            + "unknown until the pump's records settle it."
    }

    /// Forgetting the pump doesn't settle an unknown outcome.
    public var unknownOutcomeOutlivesForgetting: String {
        pick(
            "A bolus whose outcome is unknown still has to be confirmed on the pump.",
            phone: "A bolus whose outcome is unknown still has to be confirmed in faBolus.")
    }

    // MARK: - Clearing an alert

    /// The alert can't be cleared from the phone.
    public var clearOnPump: String { pick("Clear it on the pump.", phone: "faBolus can't clear it yet.") }

    /// The same, short, without a full stop.
    public var clearOnPumpShort: String { pick("Clear it on the pump", phone: "Can't clear it yet") }

    /// The same, as a button-sized label.
    public var clearOnPumpLabel: String { pick("Clear on pump", phone: "Can't clear") }

    /// The button that clears an alert from the phone. A pump with no screen is acknowledged on Dismiss, as
    /// Tandem's Mobi app words it.
    public var clearButton: String { pick("Clear", phone: "Dismiss") }

    /// The pump didn't clear it.
    public var notCleared: String {
        pick("The pump didn't clear it — clear it on the pump.", phone: "The pump didn't clear it. Try again.")
    }

    /// The pump refused to clear it.
    public var clearRefused: String {
        pick("The pump refused to clear it — clear it on the pump.", phone: "The pump refused to clear it.")
    }

    /// The pump didn't answer a clear.
    public var clearUnanswered: String {
        pick(
            "The pump didn't answer. Check the pump; the alert may still be showing.",
            phone: "The pump didn't answer. The alert may still be raised.")
    }

    /// A clear from the phone failed, as a notification says it.
    public var clearFailedNotification: String {
        pick(
            "faBolus couldn't clear this from the phone. Clear it on the pump.",
            phone: "faBolus couldn't clear this from the phone.")
    }

    /// The alert list is an old reading.
    public var checkCurrentAlerts: String {
        pick("Check the pump for its current alerts.", phone: "faBolus reads them again when the pump connects.")
    }

    // MARK: - Cancelling a bolus

    /// A cancel waiting for an answer.
    public var cancelSlow: String {
        pick(
            "No answer from the pump yet. To stop the bolus now, use the pump.",
            phone: "No answer from the pump yet. faBolus is still asking it to stop.")
    }

    /// The same, short.
    public var cancelSlowShort: String {
        pick("No answer yet. To stop it now, use the pump.", phone: "No answer yet. Still asking it to stop.")
    }

    /// The pump didn't cancel.
    public var notCancelled: String {
        pick(
            "The pump didn't cancel; the bolus may have finished. Check the pump.",
            phone: "The pump didn't cancel; the bolus may have finished.")
    }

    /// A cancel with no link.
    public var cancelNotConnected: String {
        pick("The pump isn't connected. Cancel on the pump.", phone: "The pump isn't connected.")
    }

    /// A cancel with no confirmation.
    public var cancelUnconfirmed: String {
        pick(
            "The cancel wasn't confirmed. Check the pump, and cancel there if it's still delivering.",
            phone: "The cancel wasn't confirmed. Check the bolus in faBolus, and cancel again if it's still "
                + "delivering.")
    }

    // MARK: - The pump's own settings and buttons

    /// The calculator's settings are unusable.
    public var checkTargetOnPump: String {
        pick("Check the target on the pump.", phone: "Check the target in the pump's settings.")
    }

    /// The correction factor or target is unusable.
    public var checkThemOnPump: String { pick("Check them on the pump.", phone: "Check them in the pump's settings.") }

    /// The pump's link is lost: what to do until it's back.
    public var whileDisconnected: String {
        pick(
            "Use the pump's own buttons to bolus or check status until it reconnects.",
            phone: "Keep the phone close to the pump until it reconnects.")
    }

    /// The title of the half-hour disconnect notice.
    public var disconnectedActTitle: String {
        pick("Pump disconnected — act on the pump", phone: "Pump still disconnected")
    }

    // MARK: - Bedtime

    /// The pump hasn't been read, so the bedtime check can't check it.
    public var bedtimeCheckOnPump: String { pick("Check on the pump before bed.", phone: "Open faBolus before bed.") }

    /// Auto-Off will alarm overnight.
    public var bedtimeAutoOffAction: String {
        pick("Change the setting or press a button on the pump before bed.", phone: "Change the setting before bed.")
    }

    /// The pump hasn't been read since a time, on the watch.
    public func bedtimeNotReadSince(_ time: String) -> String {
        pick("Not read since \(time): check the pump", phone: "Not read since \(time): open faBolus")
    }

    /// The pump hasn't been read at all, on the watch.
    public var bedtimeNotReadYet: String { pick("Pump not read yet: check it", phone: "Pump not read yet") }

    /// The bedtime check didn't run, on the watch.
    public var bedtimeCouldNotCheckOnWatch: String {
        pick("Pump not read at bedtime: check it before you sleep", phone: "Pump not read at bedtime")
    }

    /// The bedtime check didn't run.
    public func bedtimeCouldNotCheck(_ list: String) -> String {
        pick(
            "faBolus couldn’t read your pump at bedtime. Check its \(list) before you sleep.",
            phone: "faBolus couldn’t read your pump at bedtime. Open faBolus to check its \(list) before you sleep.")
    }

    // MARK: - Pairing

    /// Where the pump shows its code, and the one-app rule.
    public var pairingInstructions: String {
        pick(
            "On the pump: Options → Device Settings → Bluetooth → Pair Device. Unpair the official t:connect app "
                + "first — only one connection at a time.\n\nMost pumps show a 6-digit code. Older pumps (firmware "
                + "before v7.7) show a longer 16-character code with letters and numbers — enter it exactly as "
                + "shown (it is case-sensitive); faBolus pairs either way automatically.",
            phone: "Enter the pump's 6-digit pairing code, printed inside its cartridge area. Unpair the pump "
                + "from any other app first — only one connection at a time.")
    }

    /// The steps of pairing, in order, for a pump that walks the user through them (no screen of its own), as
    /// Tandem's Mobi app does: on the charging pad, then picked up and its button pressed twice, then the
    /// code. `nil` for a pump with its own screen, whose pairing screen shows the code. Nothing more about the
    /// button is said than the records show.
    public var pairingSteps: [MobiPairingPhase: String]? {
        guard !ownScreen else { return nil }
        return [
            .placeOnChargingPad: "Put the pump on its charging pad.",
            .pressButtonTwice: "Pick up the pump and press its button twice.",
            .enterCode: "Enter the 6-digit pairing code from inside the pump's cartridge area."
        ]
    }

    /// What to do when no pump is found, for a pump that takes one app at a time and pairs from its charging
    /// pad. `nil` for a pump with its own screen.
    public var pumpNotFoundHelp: String? {
        guard !ownScreen else { return nil }
        return "Can't find the pump? Unpair it from any other app, such as Tandem's Mobi app, and close that app. "
            + "Then in the iPhone's Settings → Bluetooth, tap ⓘ beside the pump and choose Forget This Device. Put "
            + "the pump back on its charging pad and search again."
    }

    /// Offering to keep the pump's fixed code on this phone, for a pump whose code doesn't change.
    public var saveCodeLabel: String { "Save this code on this iPhone" }

    /// The code field's prompt.
    public var codePrompt: String { pick("6-digit or 16-character code", phone: "6-digit code") }

    /// A code of neither kind.
    public var invalidCode: String {
        pick(
            "That isn't a pairing code. Enter the 6-digit or 16-character code the pump shows.",
            phone: "That isn't a pairing code. Enter the pump's 6-digit code.")
    }

    /// The pump rejected the code.
    public var pairingRejected: String {
        pick(
            "The pump rejected the pairing code. Pair again with a new code from the pump.",
            phone: "The pump rejected the pairing code. Check the code and pair again.")
    }

    /// The pump dropped the link while pairing.
    public var pairingDropped: String {
        // A t:slim drops the link the same way for a wrong code and for the right one with the pump off its
        // Pair Device screen, so the words name both.
        pick(
            "The pump closed the connection while pairing. The code may be wrong, or the pump may not be on its "
                + "Pair Device screen: open Pair Device on the pump and pair again with the code it shows.",
            // A Mobi drops the link at key confirmation on a wrong code (on record), and Tandem's Mobi app takes
            // the drop as a wrong code.
            // Another app still on the pump shows as a drop just after the key exchange too, so it is named.
            phone: "Incorrect pairing code, or another app is still connected to the pump. Check the 6-digit code "
                + "from inside the pump's cartridge area, unpair the pump from any other app, and try again.")
    }

    /// What pairing again after forgetting the pump takes.
    public var pairingAgain: String {
        pick("To use the pump again you pair with a new code.", phone: "To use the pump again you pair it again.")
    }

    /// The button that forgets the pump. A pump with no screen is told to unpair first, as Tandem's Mobi app
    /// does, and asked about twice, as it is there (in faBolus's own words).
    public var forgetButton: String { pick("Forget this pump", phone: "Unpair this pump") }

    /// The question before forgetting `name` (the pump's advertised name, when known).
    public func forgetTitle(name: String?) -> String {
        pick("Forget this pump?", phone: "Unpair \(name ?? "the pump") from this phone?")
    }

    /// The button that answers it.
    public var forgetConfirm: String { pick("Forget pump", phone: "Unpair it") }

    /// What forgetting does, before `pairingAgain`.
    public var forgetBody: String {
        pick(
            "faBolus disconnects and removes the pairing and the logbook.",
            phone: "The pump keeps delivering insulin with the settings it has now, but nothing can change them "
                + "until it's paired again. faBolus removes the pairing and the logbook.")
    }

    /// Why a pump with no screen isn't unpaired while a bolus goes or its outcome is unsettled: only this app
    /// can stop it or settle it.
    public var forgetRefusal: String {
        "A bolus is being delivered, or the last one's outcome isn't settled yet. Wait for it to finish, cancel "
            + "it, or review it before unpairing the pump: only faBolus can stop it or read what it did."
    }

    /// A second unpair while one is under way.
    public static let unpairUnderWay = "The pump is already being unpaired."

    /// Why another pump isn't paired while a bolus on a pump with no screen goes or its outcome is unsettled.
    public static let pairOtherRefusal =
        "A bolus is being delivered on the paired pump, or the last one's outcome isn't settled yet. Wait for it to "
        + "finish, cancel it, or review it before pairing another pump: only faBolus can stop it or read what it did."

    /// Why pairing doesn't start while a pump with no screen is linked with a bolus going or unsettled.
    public static let pairWhileLinkedRefusal =
        "A bolus is being delivered on the paired pump, or the last one's outcome isn't settled yet. Wait for it to "
        + "finish, cancel it, or review it before pairing: looking for pumps closes the link to this one, and only "
        + "faBolus can stop the bolus or read what it did."

    /// The warning before leaving a pump with no screen that can't be reached while a bolus on it is unsettled.
    public static let unreachableBolusTitle = "The pump can't be reached"
    public static let unreachableBolusBody =
        "A bolus on this pump may still be running, or its outcome isn't known, and faBolus can't reach the pump "
        + "to stop it or read what it did. Go on only if the pump is lost or broken. New boluses stay blocked "
        + "until that bolus is settled."
    public static let unpairAnyway = "Unpair anyway"
    public static let pairAnotherAnyway = "Pair another pump anyway"

    /// The second question Tandem's Mobi app asks before unpairing, or nil where the first is the only one.
    public var forgetSecondQuestion: (title: String, body: String, confirm: String)? {
        ownScreen
            ? nil
            : (
                "Really unpair?",
                "This phone can't control the pump again until you pair them once more.",
                "Unpair now"
            )
    }

    // MARK: - Naming the pumps this build takes

    /// The connected pump isn't the paired one this build delivers to. With more than one model it doesn't say
    /// which was paired: it isn't known here.
    public static func notThePairedPump(_ support: PumpSupport = .thisBuild) -> String {
        support.delivers.count > 1
            ? "The connected pump isn't the paired pump"
            : "The connected pump isn't the paired \(support.deliverableNames)"
    }

    /// The models this build connects to.
    public static func connectsOnly(_ support: PumpSupport = .thisBuild) -> String {
        let names = PumpModel.allCases.filter(support.connects.contains).map(\.displayName).joined(separator: " or ")
        return "faBolus connects only to a \(names)."
    }

    /// A pump this build refused for its model.
    public static func unsupportedModel(_ model: PumpModel) -> String {
        model.displayName.isEmpty
            ? "faBolus can't connect to this pump."
            : "This is a \(model.displayName), which faBolus doesn't connect to yet."
    }

    /// A pump whose reported model number (another model's, or none where its model must report one)
    /// contradicts the model its name or the pairing gives. It says only what was seen: the model number
    /// alone can't tell which of the two is wrong.
    public static func modelNumberMismatch(_ model: PumpModel) -> String {
        let named = model.displayName.isEmpty ? "its model" : "a \(model.displayName)"
        return "The pump didn't report \(named)'s model number, so faBolus disconnected."
    }

    /// A pump whose firmware's API version is outside the ones faBolus connects to for its model.
    public static func unsupportedAPI(_ model: PumpModel, _ api: PumpAPIVersion?) -> String {
        let pump = model.displayName.isEmpty ? "this pump" : "this \(model.displayName)"
        guard let api else { return "faBolus couldn't read \(pump)'s API version, so it disconnected." }
        return "faBolus doesn't connect to \(pump) at its firmware's API version \(api.major).\(api.minor)."
    }

    /// A pairing code of a kind the model doesn't pair with.
    public static func pairingSchemeNotAllowed(_ model: PumpModel) -> String {
        let pump = model.displayName.isEmpty ? "This pump" : "A \(model.displayName)"
        return "\(pump) pairs only with a 6-digit code, so nothing was sent. Enter the 6-digit code."
    }

    /// A model this build identifies but doesn't connect to, or `nil` for one it can't name.
    public static func notConnectedYet(_ model: PumpModel) -> String? {
        model.displayName.isEmpty ? nil : "faBolus doesn't connect to a \(model.displayName) yet."
    }
}
