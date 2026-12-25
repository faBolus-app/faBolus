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
        #expect(!policy.alertsWhileQuiet(.pumpDisconnect))
        policy.setAlertsWhileQuiet(true, for: .pumpDisconnect)
        let back = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(back.alertsWhileQuiet(.pumpDisconnect) && !back.alertsWhileQuiet(.pumpAlert))
        // A policy saved before quiet mode existed: only the bolus result and the bedtime check alert while quiet.
        let old = try JSONDecoder().decode(AlertPolicy.self, from: Data(#"{"off":[]}"#.utf8))
        #expect(!old.alertsWhileQuiet(.pumpDisconnect) && old.alertsWhileQuiet(.bolusReconciliation))
        #expect(old.alertsWhileQuiet(.bedtimeCheck))
    }

    /// Quiet mode with an end is over at that time even if nothing says so: iOS may have the app suspended then.
    @Test func alertsAreLoudAgainFromTheEndTime() throws {
        let urgent = PumpAlert(id: 17, kind: .alert, title: "Low power")
        var e = engine()
        e.handle(.quiet(true, until: t0 + 3600), now: t0)
        #expect(posts(e.handle(.pump(.alertsChanged([lowInsulin])), now: t0 + 3599)).first?.level == .passive)
        // Kept over a relaunch, the end with it.
        let saved = try JSONDecoder().decode(AlertEngine.State.self, from: JSONEncoder().encode(e.state))
        var again = AlertEngine(state: saved, policy: AlertPolicy())
        let after = posts(again.handle(.pump(.alertsChanged([lowInsulin, urgent])), now: t0 + 3600))
        // The one posted while quiet isn't sounded again; the new one is loud.
        #expect(after.count == 1 && after.first?.level == .active)
        // Turned on again with no end, it lasts.
        again.handle(.quiet(true), now: t0 + 3700)
        #expect(again.state.quietUntil == nil && again.isQuiet(at: t0 + 90 * 86400))
    }

    /// A notice still to fire is judged by when it fires: "Pump disconnected" due after quiet mode's end sounds.
    @Test func aNoticeDueAfterTheEndSounds() {
        var policy = AlertPolicy(pumpDisconnectDelay: .fifteenMinutes)
        policy.setAlertsWhileQuiet(false, for: .pumpDisconnect)
        var e = engine(policy)
        e.handle(.quiet(true, until: t0 + 20 * 60), now: t0)
        let held = posts(e.handle(.pump(.disconnected(.linkLost(code: nil))), now: t0)).filter {
            $0.category == .pumpDisconnect
        }
        #expect(held.count == 2)
        for post in held {
            let expected: AlertInterruptionLevel = post.fireDate! < t0 + 20 * 60 ? .passive : .timeSensitive
            #expect(post.level == expected)
        }
    }

    /// The backup CGM's urgent low sounds while quiet on a new install. Someone from before keeps what they had, since
    /// it can't be told from a choice, and is asked once.
    @Test func theUrgentLowSoundsWhileQuietAndEarlierUsersAreAskedOnce() throws {
        let new = AlertPolicy()
        #expect(NotificationBroker.decide(.urgentLowGlucose, policy: new, quiet: true).level == .timeSensitive)
        #expect(!new.asksAboutUrgentLow)
        var old = try JSONDecoder().decode(
            AlertPolicy.self, from: Data(#"{"off":[],"alertWhileQuiet":["bedtimeCheck"]}"#.utf8))
        #expect(NotificationBroker.decide(.urgentLowGlucose, policy: old, quiet: true).level == .passive)
        #expect(old.asksAboutUrgentLow && AlertPolicy.beforeUrgentLowWhileQuiet.asksAboutUrgentLow)
        // Changing something else doesn't answer it.
        old.setOn(false, for: .pumpClock)
        old = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(old))
        #expect(old.asksAboutUrgentLow)
        old.answerUrgentLowWhileQuiet(false)
        old = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(old))
        #expect(!old.asksAboutUrgentLow && !old.alertsWhileQuiet(.urgentLowGlucose))
        // Nothing to ask of someone who turned the alert off.
        var off = AlertPolicy.beforeUrgentLowWhileQuiet
        off.setOn(false, for: .urgentLowGlucose)
        #expect(!off.asksAboutUrgentLow)
    }

    /// A new install's settings are saved as it starts, so its second launch isn't taken for an earlier user's.
    @Test func aNewInstallIsNotAskedOnItsSecondLaunch() async {
        let store = MemoryAlertStore()
        func launch() async -> AlertCoordinator {
            let c = AlertCoordinator(
                store: store, scheduler: FakeScheduler(), ledger: DurableBolusLedger(store: nil, now: t0),
                tickInterval: nil, clock: { [t0] in t0 })
            await c.start(events: AsyncStream { _ in })
            return c
        }
        _ = await launch()
        #expect(await launch().policy == AlertPolicy())
        // A state from before with no settings saved is someone who never changed any.
        let earlier = MemoryAlertStore()
        try? earlier.saveState(AlertEngine.State())
        let c = AlertCoordinator(
            store: earlier, scheduler: FakeScheduler(), ledger: DurableBolusLedger(store: nil, now: t0),
            tickInterval: nil, clock: { [t0] in t0 })
        #expect(await c.policy.asksAboutUrgentLow)
    }

    /// Each of the pump's glucose alerts has its own choice while quiet, starting as its category's was: Control-IQ low is
    /// a low, though the pump sends it with its own problems.
    @Test func eachPumpAlertHasItsOwnChoiceWhileQuiet() throws {
        func level(_ alert: PumpAlertSwitch, _ policy: AlertPolicy) -> AlertInterruptionLevel? {
            NotificationBroker.decide(alert.category, policy: policy, quiet: true, alert: alert).level
        }
        // As stored before: only the pump's glucose alerts let through.
        var policy = try JSONDecoder().decode(
            AlertPolicy.self, from: Data(#"{"off":[],"alertWhileQuiet":["pumpCgmAlert"]}"#.utf8))
        #expect(level(.lowGlucose, policy) == .active && level(.controlIQLow, policy) == .passive)
        for alert in PumpAlertSwitch.Topic.low.alerts { policy.setAlertsWhileQuiet(true, for: alert) }
        // Other pump problems have their own row, which leaves Control-IQ's alerts as they are.
        policy.setAlertsWhileQuiet(true, for: .pumpAlert)
        policy.setAlertsWhileQuiet(false, for: .pumpAlert)
        policy = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(PumpAlertSwitch.Topic.low.alerts.allSatisfy { level($0, policy) == .active })
        #expect(level(.controlIQHigh, policy) == .passive && level(.highGlucose, policy) == .active)
        #expect(!policy.alertsWhileQuiet(.pumpAlert))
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
