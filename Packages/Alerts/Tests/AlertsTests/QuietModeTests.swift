import Foundation
import Testing
import faBolusCore

@testable import Alerts

/// faBolus's quiet mode: while it is on, what the user hasn't let alert while quiet is posted passive (to the
/// list, silently; the watch doesn't vibrate), never dropped; the bolus result always alerts; and what is
/// already posted keeps its level when quiet mode turns on or off.
@Suite struct QuietModeTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let lowInsulin = PumpAlert(id: 0, kind: .alert, title: "Low insulin")

    func engine(_ policy: AlertPolicy = AlertPolicy()) -> AlertEngine {
        var e = AlertEngine(policy: policy)
        e.handle(.launched(LedgerView(entries: [], unreadable: false), pumpPaired: false), now: t0)
        return e
    }

    func posts(_ pending: [AlertEngine.Pending]) -> [AlertRequest] {
        pending.compactMap { if case .post(let r) = $0.effect { r } else { nil } }
    }

    @Test func quietPostsPassiveAndTheWatchStaysStill() {
        var e = engine()
        e.handle(.quiet(true), now: t0)
        let post = posts(e.handle(.pump(.alertsChanged([lowInsulin])), now: t0)).first
        #expect(post?.level == .passive)
        #expect(e.active(now: t0).first?.watchIntent == .quiet)
    }

    @Test func aCategoryLetThroughStillAlerts() {
        var policy = AlertPolicy()
        policy.setAlertsWhileQuiet(true, for: .pumpAlert)
        var e = engine(policy)
        e.handle(.quiet(true), now: t0)
        #expect(posts(e.handle(.pump(.alertsChanged([lowInsulin])), now: t0)).first?.level == .active)
    }

    @Test func theBolusResultIsNeverQuieted() {
        var policy = AlertPolicy()
        policy.setAlertsWhileQuiet(false, for: .bolusReconciliation)
        #expect(policy.alertsWhileQuiet(.bolusReconciliation))
        let d = NotificationBroker.decide(.bolusReconciliation, policy: policy, quiet: true)
        #expect(d.level == .timeSensitive)
    }

    @Test func turningQuietOnOrOffRepostsNothingShowing() {
        var e = engine()
        e.handle(.pump(.alertsChanged([lowInsulin])), now: t0)
        #expect(posts(e.handle(.quiet(true), now: t0 + 60)).isEmpty)
        #expect(e.active(now: t0 + 60).first?.phoneIntent == .alert)
        e.handle(.quiet(false), now: t0 + 120)
        // One posted while quiet stays quiet after: it isn't sounded again in the morning.
        e.handle(.quiet(true), now: t0 + 180)
        let quiet = PumpAlert(id: 17, kind: .alert, title: "Low insulin")
        e.handle(.pump(.alertsChanged([lowInsulin, quiet])), now: t0 + 240)
        #expect(posts(e.handle(.quiet(false), now: t0 + 300)).isEmpty)
    }

    /// One the OS holds but hasn't shown yet follows quiet mode as it fires: a delayed alert scheduled before a
    /// quiet night doesn't sound in it, and one scheduled in it does sound after it.
    @Test func oneNotYetShownFollowsQuietMode() {
        var policy = AlertPolicy()
        policy.setAlertsWhileQuiet(false, for: .bedtimeCheck)
        var e = engine(policy)
        let later = BedtimeNotice(kind: .couldNotCheck, title: "t", body: "b", fireDate: t0 + 900, until: t0 + 9 * 3600)
        #expect(posts(e.handle(.bedtime(later), now: t0)).first?.level == .timeSensitive)
        #expect(posts(e.handle(.quiet(true), now: t0 + 60)).first?.level == .passive)
        #expect(posts(e.handle(.quiet(false), now: t0 + 120)).first?.level == .timeSensitive)
        // Once it has fired, it keeps its level.
        e.handle(.quiet(true), now: t0 + 900)
        #expect(posts(e.handle(.quiet(false), now: t0 + 960)).isEmpty)
    }

    @Test func quietModeSurvivesARelaunch() throws {
        var e = engine()
        e.handle(.quiet(true), now: t0)
        let saved = try JSONDecoder().decode(AlertEngine.State.self, from: JSONEncoder().encode(e.state))
        #expect(saved.quiet)
    }

    @Test func thePolicyKeepsWhatAlertsWhileQuiet() throws {
        var policy = AlertPolicy()
        #expect(!policy.alertsWhileQuiet(.urgentLowGlucose))
        policy.setAlertsWhileQuiet(true, for: .urgentLowGlucose)
        let back = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(back.alertsWhileQuiet(.urgentLowGlucose) && !back.alertsWhileQuiet(.pumpAlert))
        // A policy saved before quiet mode existed: only the bolus result and the bedtime check alert while quiet.
        let old = try JSONDecoder().decode(AlertPolicy.self, from: Data(#"{"off":[]}"#.utf8))
        #expect(!old.alertsWhileQuiet(.pumpDisconnect) && old.alertsWhileQuiet(.bolusReconciliation))
        #expect(old.alertsWhileQuiet(.bedtimeCheck))
    }

    /// The bedtime check alerts while quiet until the user turns that off, and a choice to quiet it is kept.
    @Test func theBedtimeCheckAlertsWhileQuietByDefault() throws {
        var policy = AlertPolicy()
        #expect(policy.alertsWhileQuiet(.bedtimeCheck))
        #expect(NotificationBroker.decide(.bedtimeCheck, policy: policy, quiet: true).level == .timeSensitive)
        policy.setAlertsWhileQuiet(false, for: .bedtimeCheck)
        let back = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(!back.alertsWhileQuiet(.bedtimeCheck))
        #expect(NotificationBroker.decide(.bedtimeCheck, policy: back, quiet: true).level == .passive)
    }
}
