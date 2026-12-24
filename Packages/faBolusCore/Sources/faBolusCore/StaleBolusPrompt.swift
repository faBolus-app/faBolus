import Foundation

/// The question asked when a bolus is composed while the current CGM reading is **stale**: when the reading may
/// be offered, and the words.
///
/// A stale reading is left out of the correction unless the user includes it. The phone asks
/// (`PhoneDosePrompt.staleGlucose`), and the answers are `PhoneDoseAnswers.StaleGlucose`, or cancel, which sends
/// nothing; a remote says so in its request.
///
/// **Safety framing.** Including the reading doses off a **stale-but-REAL measured** value the user
/// explicitly chooses to trust. That is categorically different from dosing off a *predicted / modelled*
/// glucose (which is prohibited): no projection is invented, the user is warned, and the choice is
/// **per-attempt — never sticky, never a default, and never auto-selected.** It is an insulin-INCREASING
/// override.
public enum StaleBolusPrompt {

    /// Whether the **include-the-stale-reading** OPTION may be OFFERED for the current reading (Addendum B
    /// includable-age cap). True only when a reading EXISTS *and* its age is inside the includable window
    /// `(glucoseStaleAfter, maxIncludableGlucoseAge]` — genuinely stale, yet no older than the includable cap. This is
    /// the SAME single bound `DoseComposer` applies to both the phone and remotes
    /// (`GlucoseFreshness.withinIncludableStaleness`).
    ///
    /// A reading OLDER than the cap — or fresh, missing, or future-skewed — returns false, so the caller must
    /// fall closed to carbs-only exactly as it does when there is nothing to include. So an include offered off
    /// this predicate can never dose an insulin-INCREASING correction off a reading of arbitrary age.
    public static func mayOfferInclude(
        glucoseMgdl: Int?, glucoseDate: Date?, thresholds: FreshnessThresholds, now: Date = Date()
    ) -> Bool {
        guard glucoseMgdl != nil else { return false }
        return GlucoseFreshness.withinIncludableStaleness(glucoseDate, thresholds: thresholds, now: now)
    }

    /// Shared warning lead every surface shows (each renders its own three buttons around it), so the
    /// wording — including that the stale value was DROPPED from the dose — is identical everywhere.
    /// With `carbsOff` (no carbs in the dose) the dose without the correction is said as that.
    public static func warningMessage(glucoseMgdl: Int, glucoseDate: Date, now: Date = Date(), carbsOff: Bool = false)
        -> String
    {
        // "is from 30 min ago"; a reading timed ahead of this phone's clock is said so in words.
        let age = GlucoseFreshness.ageLabel(for: glucoseDate, now: now)
        let when = age == "clock ahead" ? "is timed ahead of this phone's clock" : "is from \(age)"
        return "Your CGM reading (\(glucoseMgdl) mg/dL) \(when) "
            + "and was left out of this dose. Include it in the correction, "
            + (carbsOff ? "bolus with no correction" : "bolus for carbs only") + ", or cancel?"
    }
}
