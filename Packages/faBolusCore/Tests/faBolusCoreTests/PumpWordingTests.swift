import Testing

@testable import faBolusCore

/// The one wording seam: a t:slim, and a pump not yet identified, get the words the app used before the
/// seam; a pump whose display is the phone never gets sent to the pump.
struct PumpWordingTests {
    private static let tslim = PumpWording(.tslimX2)

    /// Every phrase, for comparing wordings whole.
    private static func phrases(_ w: PumpWording) -> [String] {
        [
            w.unknownOutcome, w.unknownOutcomeOnRemote, w.checkBeforeDosingAgain, w.unknownOutcomeBlock,
            w.ledgerUnreadable, w.ledgerUnreadableNotification, w.outcomeNotSaved, w.eraseRefusal,
            w.checkLastBolusThenReview, w.requestIdReusedOnRemote, w.ledgerUnreadableOnRemote, w.checkedThePump,
            w.checkedThisBolusQuestion, w.checkedEveryBolusQuestion, w.unreadableRecordExplanation, w.yesCheckedThePump,
            w.unknownOutcomeOutlivesForgetting, w.clearOnPump, w.clearOnPumpShort, w.clearOnPumpLabel, w.notCleared,
            w.clearRefused, w.clearUnanswered, w.clearFailedNotification, w.checkCurrentAlerts, w.cancelSlow,
            w.cancelSlowShort, w.notCancelled, w.cancelNotConnected, w.cancelUnconfirmed, w.checkTargetOnPump,
            w.checkThemOnPump, w.whileDisconnected, w.disconnectedActTitle, w.bedtimeCheckOnPump,
            w.bedtimeAutoOffAction, w.bedtimeNotReadSince("22:00"), w.bedtimeNotReadYet,
            w.bedtimeCouldNotCheckOnWatch, w.bedtimeCouldNotCheck("insulin"), w.pairingInstructions, w.codePrompt,
            w.invalidCode, w.pairingRejected, w.pairingDropped, w.pairingAgain
        ]
    }

    @Test func aTslimGetsTodaysWords() {
        let w = Self.tslim
        #expect(w.unknownOutcome == "Bolus sent but outcome is unknown — verify on the pump before retrying.")
        #expect(w.unknownOutcomeOnRemote == "Bolus sent but outcome is unknown — check the pump before dosing again.")
        #expect(w.checkBeforeDosingAgain == "Check the pump before dosing again.")
        #expect(
            w.unknownOutcomeBlock
                == "The last bolus's outcome isn't confirmed yet. Bolusing resumes once the app reads it from the "
                + "pump's history, or once you check the pump and confirm.")
        #expect(
            w.ledgerUnreadable
                == "Delivery is locked: the safety ledger is unreadable. Check the pump/t:connect for any "
                + "unconfirmed bolus before dosing again.")
        #expect(
            w.ledgerUnreadableNotification
                == "A previous bolus can’t be reconciled — the safety record is unreadable. Verify on the "
                + "pump/t:connect before dosing again.")
        #expect(
            w.outcomeNotSaved
                == "Delivery is locked: the last bolus outcome could not be saved. Check the pump/t:connect; "
                + "delivery resumes once the safety ledger is written.")
        #expect(
            w.eraseRefusal
                == "A bolus is in progress or its outcome is unknown. Resolve it (check the pump, then confirm in "
                + "faBolus) before deleting data.")
        #expect(w.checkLastBolusThenReview == "Check the pump's last bolus, then review the dose again.")
        #expect(
            w.requestIdReusedOnRemote
                == "This request's ID was already used for another bolus, so this one wasn't sent — check the pump "
                + "and the phone before dosing again.")
        #expect(
            w.ledgerUnreadableOnRemote
                == "The phone can't read its bolus record, so it can't tell whether this request was delivered — "
                + "check the pump and the phone before dosing again.")
        #expect(w.checkedThePump == "I checked the pump")
        #expect(w.checkedThisBolusQuestion == "Did you check the pump's history for this bolus?")
        #expect(w.checkedEveryBolusQuestion == "Did you check the pump's history for every recent bolus?")
        #expect(
            w.unreadableRecordExplanation
                == "faBolus can't read its record of recent boluses, so it doesn't know whether one is unconfirmed. "
                + "Confirming starts a new record and lets you bolus again.")
        #expect(w.yesCheckedThePump == "Yes, I checked the pump")
        #expect(
            w.unknownOutcomeOutlivesForgetting
                == "A bolus whose outcome is unknown still has to be confirmed on the pump.")
        #expect(w.clearOnPump == "Clear it on the pump.")
        #expect(w.clearOnPumpShort == "Clear it on the pump")
        #expect(w.clearOnPumpLabel == "Clear on pump")
        #expect(w.notCleared == "The pump didn't clear it — clear it on the pump.")
        #expect(w.clearRefused == "The pump refused to clear it — clear it on the pump.")
        #expect(w.clearUnanswered == "The pump didn't answer. Check the pump; the alert may still be showing.")
        #expect(w.clearFailedNotification == "faBolus couldn't clear this from the phone. Clear it on the pump.")
        #expect(w.checkCurrentAlerts == "Check the pump for its current alerts.")
        #expect(w.cancelSlow == "No answer from the pump yet. To stop the bolus now, use the pump.")
        #expect(w.cancelSlowShort == "No answer yet. To stop it now, use the pump.")
        #expect(w.notCancelled == "The pump didn't cancel; the bolus may have finished. Check the pump.")
        #expect(w.cancelNotConnected == "The pump isn't connected. Cancel on the pump.")
        #expect(
            w.cancelUnconfirmed
                == "The cancel wasn't confirmed. Check the pump, and cancel there if it's still delivering.")
        #expect(w.checkTargetOnPump == "Check the target on the pump.")
        #expect(w.checkThemOnPump == "Check them on the pump.")
        #expect(w.whileDisconnected == "Use the pump's own buttons to bolus or check status until it reconnects.")
        #expect(w.disconnectedActTitle == "Pump disconnected — act on the pump")
        #expect(w.bedtimeCheckOnPump == "Check on the pump before bed.")
        #expect(w.bedtimeAutoOffAction == "Change the setting or press a button on the pump before bed.")
        #expect(w.bedtimeNotReadSince("22:00") == "Not read since 22:00: check the pump")
        #expect(w.bedtimeNotReadYet == "Pump not read yet: check it")
        #expect(w.bedtimeCouldNotCheckOnWatch == "Pump not read at bedtime: check it before you sleep")
        #expect(
            w.bedtimeCouldNotCheck("insulin")
                == "faBolus couldn’t read your pump at bedtime. Check its insulin before you sleep.")
        #expect(
            w.pairingInstructions
                == "On the pump: Options → Device Settings → Bluetooth → Pair Device. Unpair the official t:connect "
                + "app first — only one connection at a time.\n\nMost pumps show a 6-digit code. Older pumps "
                + "(firmware before v7.7) show a longer 16-character code with letters and numbers — enter it "
                + "exactly as shown (it is case-sensitive); faBolus pairs either way automatically.")
        #expect(w.codePrompt == "6-digit or 16-character code")
        #expect(w.invalidCode == "That isn't a pairing code. Enter the 6-digit or 16-character code the pump shows.")
        #expect(w.pairingRejected == "The pump rejected the pairing code. Pair again with a new code from the pump.")
        #expect(
            w.pairingDropped
                == "The pump closed the connection while pairing. The code may be wrong, or the pump may not be on "
                + "its Pair Device screen: open Pair Device on the pump and pair again with the code it shows.")
        #expect(w.pairingAgain == "To use the pump again you pair with a new code.")
    }

    /// Before the model is known, and whatever the API version, the words are the t:slim's.
    @Test func everyTslimAndAnUnidentifiedPumpGetTheSameWords() {
        let today = Self.phrases(Self.tslim)
        #expect(Self.phrases(.ownScreen) == today)
        #expect(Self.phrases(PumpWording(.unknown)) == today)
        for version in [PumpAPIVersion(major: 2, minor: 5), PumpAPIVersion(major: 4, minor: 1)] {
            let caps = PumpCapabilities.derive(model: .tslimX2, apiVersion: version, features: [])
            #expect(Self.phrases(PumpWording(caps)) == today)
        }
    }

    /// A pump whose display is the phone is never sent to the pump, its buttons or t:connect.
    @Test func aPumpWithoutAScreenIsNeverSentToThePump() {
        let mobi = Self.phrases(PumpWording(.mobi))
        for (phrase, tslim) in zip(mobi, Self.phrases(Self.tslim)) {
            #expect(phrase != tslim, "\(phrase)")
            for sends in ["on the pump", ", use the pump", "own buttons", "t:connect", "Check the pump.", "Pair Device"]
            {
                #expect(!phrase.localizedCaseInsensitiveContains(sends), "\(phrase)")
            }
        }
    }

    /// The link's refusals by model number, API version and pairing scheme say what was seen, name the
    /// model, and invent nothing about the pump.
    @Test func theLinksModelRefusalsSayWhatWasSeen() {
        #expect(
            PumpWording.modelNumberMismatch(.mobi)
                == "The pump didn't report a Mobi's model number, so faBolus disconnected.")
        #expect(
            PumpWording.modelNumberMismatch(.unknown)
                == "The pump didn't report its model's model number, so faBolus disconnected.")
        #expect(
            PumpWording.unsupportedAPI(.mobi, PumpAPIVersion(major: 3, minor: 6))
                == "faBolus doesn't connect to this Mobi at its firmware's API version 3.6.")
        #expect(
            PumpWording.unsupportedAPI(.mobi, nil)
                == "faBolus couldn't read this Mobi's API version, so it disconnected.")
        #expect(
            PumpWording.pairingSchemeNotAllowed(.mobi)
                == "A Mobi pairs only with a 6-digit code, so nothing was sent. Enter the 6-digit code.")
    }

    /// The words naming the models this build takes come from its support, and read as before.
    @Test func theBuildsModelsAreNamedAsBefore() {
        #expect(PumpWording.connectsOnly() == "faBolus connects only to a t:slim X2 or Mobi.")
        #expect(
            PumpWording.notThePairedPump() + ", so nothing was sent."
                == "The connected pump isn't the paired pump, so nothing was sent.")
        let tslimOnly = PumpSupport(connects: [.tslimX2], delivers: [.tslimX2])
        #expect(PumpWording.connectsOnly(tslimOnly) == "faBolus connects only to a t:slim X2.")
        #expect(PumpWording.notThePairedPump(tslimOnly) == "The connected pump isn't the paired t:slim X2")
        #expect(PumpWording.notConnectedYet(.mobi) == "faBolus doesn't connect to a Mobi yet.")
        #expect(PumpWording.notConnectedYet(.unknown) == nil)
        #expect(PumpWording.unsupportedModel(.mobi) == "This is a Mobi, which faBolus doesn't connect to yet.")
        #expect(PumpWording.unsupportedModel(.unknown) == "faBolus can't connect to this pump.")
    }
}
