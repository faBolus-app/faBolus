import Foundation
import Testing

@testable import faBolusCore

/// Control-IQ and the CGM session are read every 10 minutes when no notice brings them, so on a shorter
/// pump-status window they'd be shown stale between reads while unchanged: their window is never shorter
/// than the read interval and a minute.
@Suite struct SettingsStatusWindowTests {
    func window(_ pumpStatus: TimeInterval) -> TimeInterval {
        FreshnessThresholds(pumpStatusStaleAfter: pumpStatus).settingsStatusStaleAfter
    }

    @Test func neverShorterThanTheReadInterval() {
        #expect(window(5 * 60) == FreshnessThresholds.settingsReadInterval + 60)
        #expect(window(10 * 60) == 11 * 60)
    }

    @Test func aLongerPumpStatusWindowIsKept() {
        #expect(window(15 * 60) == 15 * 60)
        #expect(window(60 * 60) == 60 * 60)
    }

    /// A window that isn't a valid number makes every reading stale; this one doesn't turn it valid.
    @Test func anInvalidWindowStaysInvalid() {
        #expect(window(.nan).isNaN)
        #expect(window(-1) == -1)
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(Observed(true, measuredAt: now, receivedAt: now).valueIfFresh(within: window(.nan), now: now) == nil)
    }
}
