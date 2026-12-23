import Foundation
import Testing
import faBolusCore

@testable import Alerts

/// The notice held for a stop a Focus's end left waiting: handed to the OS with its time, withdrawn when the set
/// drops it, and replaced, before its time, by the app's own held in its place under its identifier.
@Suite struct ControlIQFocusScheduledTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let id = "controlIQFocus-sleep-overdue"

    func engine(policy: AlertPolicy = AlertPolicy()) -> AlertEngine {
        var e = AlertEngine(policy: policy)
        e.handle(.launched(LedgerView(entries: [], unreadable: false), pumpPaired: false), now: t0)
        return e
    }

    var held: ScheduledNotice {
        ScheduledNotice(identifier: id, title: "Sleep may still be on", body: "Open faBolus.", fireDate: t0 + 900)
    }

    func posts(_ pending: [AlertEngine.Pending]) -> [AlertRequest] {
        pending.compactMap { if case .post(let r) = $0.effect { r } else { nil } }
    }

    func withdrawals(_ pending: [AlertEngine.Pending]) -> [String] {
        pending.flatMap { each -> [String] in
            if case .withdraw(let ids) = each.effect { return ids }
            return []
        }
    }

    @Test func itIsHandedToTheOSWithItsTime() {
        var e = engine()
        let post = posts(e.handle(.controlIQFocusScheduled([held]), now: t0))
        #expect(post.map(\.identifier) == [id])
        #expect(post.first?.fireDate == t0 + 900 && post.first?.category == .controlIQFocus)
        #expect(post.first?.title == "Sleep may still be on")
        // Not shown yet: nothing in the app's list or on the watch.
        #expect(e.active(now: t0).isEmpty)
        #expect(e.active(now: t0 + 900).map(\.identifier) == [id])
        // The same set again posts nothing.
        #expect(e.handle(.controlIQFocusScheduled([held]), now: t0 + 60).isEmpty)
    }

    @Test func droppedFromTheSetItIsWithdrawn() {
        var e = engine()
        e.handle(.controlIQFocusScheduled([held]), now: t0)
        #expect(withdrawals(e.handle(.controlIQFocusScheduled([]), now: t0 + 60)) == [id])
        #expect(e.state.controlIQFocusScheduled.isEmpty)
    }

    /// The app's own notice, held in its place before its time, replaces it with one post at once and no
    /// withdrawal, so the OS has only that one to show; dropped from the set, it is withdrawn like the other.
    @Test func theAppsOwnNoticeReplacesIt() {
        var e = engine()
        e.handle(.controlIQFocusScheduled([held]), now: t0)
        var own = held
        own.title = "Sleep not stopped yet"
        own.fireDate = nil
        let told = e.handle(.controlIQFocusScheduled([own]), now: t0 + 840)
        #expect(withdrawals(told).isEmpty)
        #expect(posts(told).map(\.identifier) == [id])
        #expect(posts(told).first?.fireDate == nil && posts(told).first?.title == "Sleep not stopped yet")
        #expect(e.active(now: t0 + 840).map(\.title) == ["Sleep not stopped yet"])
        #expect(e.handle(.controlIQFocusScheduled([own]), now: t0 + 900).isEmpty)
        #expect(withdrawals(e.handle(.controlIQFocusScheduled([]), now: t0 + 960)) == [id])
    }

    /// A Control-IQ stop and the pump's sounds waiting at once are held together, each withdrawn on its own.
    @Test func twoAreHeldApart() {
        var e = engine()
        let sounds = ScheduledNotice(
            identifier: "pumpSoundsFocus-overdue", title: "The pump may still be quieter", body: "Open faBolus.",
            fireDate: t0 + 600)
        #expect(posts(e.handle(.controlIQFocusScheduled([held, sounds]), now: t0)).count == 2)
        let left = e.handle(.controlIQFocusScheduled([held]), now: t0 + 60)
        #expect(withdrawals(left) == [sounds.identifier] && posts(left).isEmpty)
        #expect(e.active(now: t0 + 900).map(\.identifier) == [id])
    }

    /// Past its time it is kept as shown while the set still holds it, posting nothing again, until withdrawn.
    @Test func pastItsTimeItIsKeptUntilWithdrawn() {
        var e = engine()
        e.handle(.controlIQFocusScheduled([held]), now: t0)
        #expect(e.handle(.controlIQFocusScheduled([held]), now: t0 + 1800).isEmpty)
        #expect(e.active(now: t0 + 1800).map(\.identifier) == [id])
        #expect(withdrawals(e.handle(.controlIQFocusScheduled([]), now: t0 + 3600)) == [id])
    }

    @Test func itsSwitchSilencesIt() {
        var policy = AlertPolicy()
        policy.setOn(false, for: .controlIQFocus)
        var e = engine(policy: policy)
        #expect(posts(e.handle(.controlIQFocusScheduled([held]), now: t0)).isEmpty)
    }

    @Test func itSurvivesARelaunch() throws {
        var e = engine()
        e.handle(.controlIQFocusScheduled([held]), now: t0)
        let saved = try JSONDecoder().decode(AlertEngine.State.self, from: JSONEncoder().encode(e.state))
        #expect(saved.controlIQFocusScheduled == [held])
        let old = try JSONDecoder().decode(AlertEngine.State.self, from: Data("{}".utf8))
        #expect(old.controlIQFocusScheduled.isEmpty)
    }

    /// The phone's clock set while it waits moves its time with it, as the OS's interval already does.
    @Test func thePhoneClockSetMovesIt() {
        var e = engine()
        e.handle(.controlIQFocusScheduled([held]), now: t0)
        e.phoneClockSet(by: 3600)
        #expect(e.state.controlIQFocusScheduled.first?.fireDate == t0 + 4500)
        #expect(posts(e.handle(.tick, now: t0 + 3600)).isEmpty)
    }
}
