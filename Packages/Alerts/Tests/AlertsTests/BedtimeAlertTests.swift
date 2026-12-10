import Foundation
import Testing
import faBolusCore

@testable import Alerts

/// The bedtime check's notice in the alert pipeline: posted time-sensitive, mirrored to the watch once it
/// has fired, held until the wake time, and one notification a night.
@Suite struct BedtimeAlertTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func engine(policy: AlertPolicy = AlertPolicy()) -> AlertEngine {
        var e = AlertEngine(policy: policy)
        e.handle(.launched(LedgerView(entries: [], unreadable: false), pumpPaired: false), now: t0)
        return e
    }

    func report(until: Date) -> BedtimeNotice {
        BedtimeNotice(
            kind: .report, title: "Before bed: charge the pump", body: "Pump battery at 20%.",
            watchBody: "Battery 20%, alert at 25%", until: until)
    }

    func posts(_ pending: [AlertEngine.Pending]) -> [AlertRequest] {
        pending.compactMap { if case .post(let r) = $0.effect { r } else { nil } }
    }

    @Test func aReportIsPostedTimeSensitiveAndReachesTheWatch() {
        var e = engine()
        let effects = e.handle(.bedtime(report(until: t0 + 9 * 3600)), now: t0)
        let post = posts(effects).first
        #expect(post?.identifier == AlertEngine.bedtimeId && post?.category == .bedtimeCheck)
        #expect(post?.level == .timeSensitive && post?.fireDate == nil)
        let active = e.active(now: t0)
        #expect(active.map(\.identifier) == [AlertEngine.bedtimeId])
        // The watch vibrates for it, capped at its alert rung.
        #expect(active.first?.watchIntent == .alert && active.first?.title == "Before bed: charge the pump")
        // The phone keeps its full words; the watch gets its short ones.
        #expect(post?.body == "Pump battery at 20%." && post?.watchBody == "Battery 20%, alert at 25%")
        #expect(active.first?.body == "Pump battery at 20%." && active.first?.watchBody == "Battery 20%, alert at 25%")
    }

    @Test func itGoesAtTheWakeTime() {
        var e = engine()
        e.handle(.bedtime(report(until: t0 + 3600)), now: t0)
        let effects = e.handle(.tick, now: t0 + 3600)
        #expect(effects.contains { $0.effect == .withdraw([AlertEngine.bedtimeId]) })
        #expect(e.active(now: t0 + 3600).isEmpty)
    }

    @Test func aFallbackWaitsForItsTimeAndAReportReplacesIt() {
        var e = engine()
        let fallback = BedtimeNotice(
            kind: .couldNotCheck, title: "t", body: "b", fireDate: t0 + 900, until: t0 + 9 * 3600)
        let first = posts(e.handle(.bedtime(fallback), now: t0))
        #expect(first.first?.fireDate == t0 + 900)
        // Held by the OS but not yet shown: nothing for the watch.
        #expect(e.active(now: t0).isEmpty)
        // A check replaces it under the same identifier: one notification.
        let replaced = e.handle(.bedtime(report(until: t0 + 9 * 3600)), now: t0 + 300)
        #expect(posts(replaced).map(\.identifier) == [AlertEngine.bedtimeId])
        #expect(!replaced.contains { if case .withdraw = $0.effect { true } else { false } })
        #expect(posts(replaced).first?.fireDate == nil)
    }

    @Test func theSameNoticeAgainPostsNothing() {
        var e = engine()
        let notice = report(until: t0 + 9 * 3600)
        e.handle(.bedtime(notice), now: t0)
        #expect(posts(e.handle(.bedtime(notice), now: t0 + 60)).isEmpty)
    }

    @Test func noNoticeWithdrawsIt() {
        var e = engine()
        e.handle(.bedtime(report(until: t0 + 9 * 3600)), now: t0)
        let effects = e.handle(.bedtime(nil), now: t0 + 60)
        #expect(effects.contains { $0.effect == .withdraw([AlertEngine.bedtimeId]) })
    }

    @Test func itsSwitchSilencesIt() {
        var policy = AlertPolicy()
        policy.setOn(false, for: .bedtimeCheck)
        var e = engine(policy: policy)
        #expect(posts(e.handle(.bedtime(report(until: t0 + 9 * 3600)), now: t0)).isEmpty)
        #expect(e.active(now: t0).isEmpty)
    }

    @Test func theNoticeSurvivesARelaunch() throws {
        var e = engine()
        e.handle(.bedtime(report(until: t0 + 9 * 3600)), now: t0)
        let saved = try JSONDecoder().decode(AlertEngine.State.self, from: JSONEncoder().encode(e.state))
        #expect(saved.bedtime == e.state.bedtime)
        // A state saved before the bedtime check existed reads with none.
        let old = try JSONDecoder().decode(AlertEngine.State.self, from: Data("{}".utf8))
        #expect(old.bedtime == nil)
    }

    /// The Hue lights read it as a condition, whether or not its notification is on; a fallback or an all
    /// clear isn't one.
    @Test func aReportIsAConditionWithOrWithoutItsNotification() {
        var policy = AlertPolicy()
        policy.setOn(false, for: .bedtimeCheck)
        var e = engine(policy: policy)
        e.handle(.bedtime(report(until: t0 + 9 * 3600)), now: t0)
        #expect(e.conditions == [.bedtimeCheck])
        e.handle(.bedtime(BedtimeNotice(kind: .allClear, title: "t", body: "b", until: t0 + 9 * 3600)), now: t0)
        #expect(e.conditions.isEmpty)
        e.handle(.bedtime(nil), now: t0)
        #expect(e.conditions.isEmpty)
    }
}
