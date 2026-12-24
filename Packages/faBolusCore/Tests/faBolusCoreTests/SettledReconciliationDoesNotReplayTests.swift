import Testing
import Foundation
@testable import faBolusCore

/// A settled reconciliation must be announced once and then stop. The announce-once rule itself lives in the alert
/// engine (`AlertsTests.RelaunchTests`), which follows the ledger; here, the per-request notification key it posts
/// under.
@Suite struct SettledReconciliationDoesNotReplayTests {
    /// The key's text is fixed: a notification an older build posted under it is still replaced.
    @Test func theReconciliationDedupeKeyIsUnchanged() {
        let key = RemoteBolusLedger.reconciliationDedupeKey(peerId: "garmin", requestId: "req-1")
        #expect(key == "reconcile-garmin-req-1")
    }
}
