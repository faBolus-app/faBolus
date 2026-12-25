import Foundation
import Testing
import StatusContent

@testable import PhoneApp

@Suite struct LiveActivityPlanTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func card(_ id: String, live: Bool, hoursAgo: Double?) -> LiveActivityPlan.Listed {
        .init(id: id, isLive: live, startedAt: hoursAgo.map { now.addingTimeInterval(-$0 * 3600) })
    }

    /// The reported bug: iOS ended the card at 8 hours but still shows it; opening the app started a second
    /// one beside it. Now the ended one goes first.
    @Test func anEndedCardStillShowingIsEndedBeforeANewOneStarts() {
        let plan = LiveActivityPlan.decide([card("old", live: false, hoursAgo: 8.5)], appActive: true, now: now)
        #expect(plan == .init(update: nil, end: ["old"], start: true))
    }

    /// In the background nothing can be started, so the ended card stays rather than leaving nothing.
    @Test func anEndedCardStaysInTheBackground() {
        let plan = LiveActivityPlan.decide([card("old", live: false, hoursAgo: 8.5)], appActive: false, now: now)
        #expect(plan == .init(update: nil, end: [], start: false))
    }

    @Test func oneLiveCardIsUpdated() {
        let plan = LiveActivityPlan.decide([card("a", live: true, hoursAgo: 1)], appActive: false, now: now)
        #expect(plan == .init(update: "a", end: [], start: false))
    }

    /// A duplicate, however it arose, doesn't stay: the newest live card is kept and the rest end.
    @Test func extraCardsEndAndTheNewestLiveOneIsKept() {
        let plan = LiveActivityPlan.decide(
            [
                card("older", live: true, hoursAgo: 3), card("ended", live: false, hoursAgo: 9),
                card("newest", live: true, hoursAgo: 0.1)
            ],
            appActive: false, now: now)
        #expect(plan.update == "newest")
        #expect(Set(plan.end) == ["older", "ended"])
        #expect(!plan.start)
    }

    /// While the app is open, a card over an hour old is replaced: one kept at bedtime because it was only a few hours
    /// old ended in the night.
    @Test func anOlderCardIsReplacedInTheForeground() {
        let old = card("a", live: true, hoursAgo: 3)
        #expect(
            LiveActivityPlan.decide([old], appActive: true, now: now) == .init(update: nil, end: ["a"], start: true))
        #expect(LiveActivityPlan.decide([old], appActive: false, now: now) == .init(update: "a", end: [], start: false))
        let young = card("b", live: true, hoursAgo: 0.9)
        #expect(LiveActivityPlan.decide([young], appActive: true, now: now).update == "b")
    }

    /// A card whose buttons are in use isn't taken away under the user's finger until iOS is about to end it.
    @Test func aCardInUseIsReplacedOnlyNearTheEnd() {
        let decide = { hours in
            LiveActivityPlan.decide(
                [self.card("a", live: true, hoursAgo: hours)], appActive: true, busy: true, now: self.now)
        }
        #expect(decide(6.9).update == "a")
        #expect(decide(7.1).start)
    }

    /// In the background the app ends the card shortly before iOS would, and leaves it up to say so.
    @Test func aCardNearingEightHoursIsFinishedInTheBackground() {
        let decide = { (hours: Double, busy: Bool) in
            LiveActivityPlan.decide(
                [self.card("a", live: true, hoursAgo: hours), self.card("old", live: false, hoursAgo: 9)],
                appActive: false, busy: busy, now: self.now)
        }
        #expect(decide(7.7, false) == .init(update: "a", end: ["old"], start: false))
        #expect(decide(7.8, false) == .init(update: nil, end: ["old"], start: false, finish: "a"))
        #expect(decide(7.8, true) == .init(update: "a", end: ["old"], start: false), "a bolus on it is in progress")
    }

    /// A card started before its time was recorded (an earlier build) is kept until iOS ends it.
    @Test func aCardWithNoStartTimeIsKept() {
        let plan = LiveActivityPlan.decide([card("a", live: true, hoursAgo: nil)], appActive: true, now: now)
        #expect(plan == .init(update: "a", end: [], start: false))
    }

    @Test func nothingListedStartsOnlyInTheForeground() {
        #expect(LiveActivityPlan.decide([], appActive: true, now: now) == .init(update: nil, end: [], start: true))
        #expect(LiveActivityPlan.decide([], appActive: false, now: now) == .init(update: nil, end: [], start: false))
    }
}

/// A Live Activity host with only an ended card on screen: iOS ended it, but it's still listed.
@MainActor
private final class EndedCardHost: LiveActivityHosting {
    var isRunning: Bool { false }
    private(set) var anyListed = true
    private(set) var ended = 0
    func show(_ content: LiveActivityContent, staleDate: Date?, appActive: Bool) {}
    func end() {
        ended += 1
        anyListed = false
    }
}

@Suite @MainActor struct LiveActivitySwitchOffTests {
    /// Switching the Live Activity off takes an ended card off the Lock Screen too.
    @Test func switchingOffEndsAnEndedCardStillShowing() async {
        let phone = Phone()
        let host = EndedCardHost()
        let model = await phone.launch(liveActivity: host)
        _ = await phone.until(model) { model.pump.link == .connected }
        model.settings.liveActivityEnabled = false
        await phone.settle(model)
        #expect(host.ended >= 1)
        #expect(!host.anyListed)
        await model.shutdown()
    }
}

/// A Live Activity host whose card is due for its age, and which records each call to `show`.
@MainActor
private final class DueCardHost: LiveActivityHosting {
    let isRunning = true
    var due = false
    private(set) var shows = 0
    func isDue(_ content: LiveActivityContent, appActive: Bool) -> Bool { due }
    func show(_ content: LiveActivityContent, staleDate: Date?, appActive: Bool) { shows += 1 }
    func end() {}
}

@Suite @MainActor struct LiveActivityDueTests {
    /// A card due to be replaced or ended doesn't wait for its contents to change.
    @Test func aDueCardIsShownThoughNothingChanged() async {
        let phone = Phone()
        let host = DueCardHost()
        let model = await phone.launch(liveActivity: host)
        model.settings.liveActivityEnabled = true
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.settle(model)
        model.publishSurfaces(appActive: false)
        #expect(host.shows > 0)
        let before = host.shows
        model.publishSurfaces(appActive: false)
        #expect(host.shows == before, "nothing changed")
        host.due = true
        model.publishSurfaces(appActive: false)
        #expect(host.shows == before + 1)
        await model.shutdown()
    }
}
