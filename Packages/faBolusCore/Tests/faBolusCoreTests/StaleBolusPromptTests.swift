import Testing
import Foundation
@testable import faBolusCore

/// When a stale CGM reading may be offered for a correction, and the words of the question. The question itself,
/// and what each answer doses, is in `DoseComposerPhoneTests` and `DoseComposerRemoteTests`.
struct StaleBolusPromptTests {

    /// Addendum B includable-age cap: `mayOfferInclude` offers the include-stale option ONLY for a reading
    /// inside the window `(glucoseStaleAfter, maxIncludableGlucoseAge]`. A within-cap reading (10 min) offers it; a
    /// beyond-cap one (20 min) does NOT (too old to dose a correction from → carbs-only); fresh, missing, and
    /// future-skewed all return false. The windows are passed in, so the boundary is unambiguous.
    @Test func mayOfferIncludeRespectsTheIncludableAgeCap() {
        let t = FreshnessThresholds(glucoseStaleAfter: 6 * 60, maxIncludableGlucoseAge: 15 * 60)

        let now = Date(timeIntervalSince1970: 1_000_000)
        let fresh = now.addingTimeInterval(-2 * 60)  // 2 min — fresh
        let within = now.addingTimeInterval(-10 * 60)  // 10 min — stale, within cap
        let beyond = now.addingTimeInterval(-20 * 60)  // 20 min — stale, OLDER than the cap
        let future = now.addingTimeInterval(60 * 60)  // 1 h ahead — beyond future-skew tolerance

        #expect(StaleBolusPrompt.mayOfferInclude(glucoseMgdl: 200, glucoseDate: within, thresholds: t, now: now))
        #expect(!StaleBolusPrompt.mayOfferInclude(glucoseMgdl: 200, glucoseDate: beyond, thresholds: t, now: now))
        #expect(!StaleBolusPrompt.mayOfferInclude(glucoseMgdl: 200, glucoseDate: fresh, thresholds: t, now: now))
        #expect(!StaleBolusPrompt.mayOfferInclude(glucoseMgdl: 200, glucoseDate: future, thresholds: t, now: now))
        #expect(!StaleBolusPrompt.mayOfferInclude(glucoseMgdl: nil, glucoseDate: within, thresholds: t, now: now))
        // Boundary: exactly AT the cap is includable (closed upper bound); one second past is not.
        #expect(
            StaleBolusPrompt.mayOfferInclude(
                glucoseMgdl: 200, glucoseDate: now.addingTimeInterval(-15 * 60), thresholds: t, now: now))
        #expect(
            !StaleBolusPrompt.mayOfferInclude(
                glucoseMgdl: 200, glucoseDate: now.addingTimeInterval(-15 * 60 - 1), thresholds: t, now: now))
    }

    /// The warning reads as a sentence: the reading "is from" its age, or is said to be timed ahead.
    @Test func theWarningSaysHowOldTheReadingIs() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(
            StaleBolusPrompt.warningMessage(glucoseMgdl: 180, glucoseDate: now.addingTimeInterval(-30 * 60), now: now)
                .hasPrefix("Your CGM reading (180 mg/dL) is from 30 min ago and was left out"))
        #expect(
            StaleBolusPrompt.warningMessage(glucoseMgdl: 180, glucoseDate: now.addingTimeInterval(3600), now: now)
                .contains("is timed ahead of this phone's clock"))
    }
}
