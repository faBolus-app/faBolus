import Foundation
import Testing

@testable import faBolusCore

/// The pump's sounds following a Focus: each kind set on its own, what was there before put back, and nothing of the
/// user's undone.
@Suite struct PumpSoundsAutomationTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private static let own = PumpSoundsSetting(
        sounds: PumpSounds(quickBolus: 0, bolus: 3, reminders: 0, alerts: 0, alarms: 0), cgm: .normal)

    /// A pump that takes what it is sent, and the planner beside it.
    private struct Bench {
        var pump = PumpSoundsAutomationTests.own
        var planner = PumpSoundsFocusPlanner()
        var writes = 0

        func conditions(
            offered: Bool = true, enabled: Bool = true, ready: Bool = true, readAt: Date? = PumpSoundsAutomationTests.t0
        ) -> PumpSoundsFocusPlanner.Conditions {
            .init(offered: offered, enabled: enabled, waiting: ready ? nil : .notConnected, focusReadAt: readAt)
        }

        /// The Focus asks for `ask`; any write goes and ends as `outcome` says, reaching the pump when `reaches`.
        @discardableResult mutating func focus(
            _ ask: PumpSoundsAsk, enabled: Bool = true, ready: Bool = true,
            outcome: PumpSoundsAutomationOutcome = .done, reaches: Bool = true, at now: Date = t0
        ) -> PumpSoundsFocusPlanner.Report? {
            let step = planner.update(asks: ask, conditions: conditions(enabled: enabled, ready: ready), now: now)
            guard case .send(let send) = step else { return nil }
            let read = pump
            let target = send.target(from: read)
            guard target != read else {
                return planner.sent(send, result: PumpSoundsAutomationResult(.unchanged, read: read), now: now)
            }
            let step1 = planner.willSend(send, over: read)
            #expect(step1)
            writes += 1
            if reaches { pump = target }
            return planner.sent(send, result: PumpSoundsAutomationResult(outcome, read: read), now: now)
        }
    }

    private static let quiet = PumpSoundsAsk(sounds: [.alerts: .vibrate, .alarms: .lowBeep], cgm: .soft)

    @Test func eachKindIsSetAndPutBack() {
        var bench = Bench()
        let step2 = bench.focus(Self.quiet)
        #expect(step2 == .set(Self.quiet))
        #expect(bench.pump.sounds == PumpSounds(quickBolus: 0, bolus: 3, reminders: 0, alerts: 3, alarms: 2))
        #expect(bench.pump.cgm == .soft)
        let step3 = bench.focus(Self.quiet)
        #expect(step3 == nil && bench.writes == 1, "set once")
        let step4 = bench.focus(PumpSoundsAsk())
        #expect(step4 == .putBack)
        #expect(bench.pump == Self.own)
        #expect(!bench.planner.holdsChanges && !bench.planner.isPending)
    }

    /// A kind changed since is the user's: it stays, and the others go back.
    @Test func whatChangedSinceIsLeft() {
        var bench = Bench()
        bench.focus(Self.quiet)
        bench.pump.sounds.alerts = 1
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump.sounds.alerts == 1 && bench.pump.sounds.alarms == 0 && bench.pump.cgm == .normal)
    }

    /// The user choosing the very sound a Focus had set keeps it past the Focus.
    @Test func whatTheUserSetsIsTheirs() {
        var bench = Bench()
        bench.focus(Self.quiet)
        bench.planner.userChanged(PumpSoundsAsk(sounds: [.alerts: .vibrate]))
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump.sounds.alerts == 3 && bench.pump.sounds.alarms == 0)
    }

    /// One Focus straight after another: the kinds the second leaves alone go back, and the end brings the sounds
    /// from before the first.
    @Test func oneFocusAfterAnotherKeepsTheFirstSounds() {
        var bench = Bench()
        bench.focus(Self.quiet)
        bench.focus(PumpSoundsAsk(sounds: [.alerts: .mediumBeep, .reminders: .vibrate]))
        #expect(bench.pump.sounds == PumpSounds(quickBolus: 0, bolus: 3, reminders: 3, alerts: 1, alarms: 0))
        #expect(bench.pump.cgm == .normal)
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump == Self.own)
    }

    /// Before the write goes, what it changes is held, and survives a relaunch with the answer lost.
    @Test func aRelaunchMidWriteStillPutsBack() throws {
        var bench = Bench()
        guard
            case .send(let send) = bench.planner.update(asks: Self.quiet, conditions: bench.conditions(), now: Self.t0)
        else {
            Issue.record("no write")
            return
        }
        let step5 = bench.planner.willSend(send, over: bench.pump)
        #expect(step5)
        bench.pump = send.target(from: bench.pump)
        let saved = try JSONEncoder().encode(bench.planner)
        bench.planner = try JSONDecoder().decode(PumpSoundsFocusPlanner.self, from: saved).relaunched()
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump == Self.own)
    }

    /// A change the pump never confirmed, taken or not, is undone all the same, whichever sound it left.
    @Test(arguments: [true, false]) func anUnconfirmedChangeIsUndone(_ reached: Bool) {
        var bench = Bench()
        bench.focus(Self.quiet)
        let next = PumpSoundsAsk(sounds: [.alerts: .lowBeep])
        let step6 = bench.focus(next, outcome: .unconfirmed, reaches: reached)
        #expect(step6 == nil, "tried again first")
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump == Self.own)
    }

    /// Unconfirmed twice: given up and said, not asked on every event in between.
    @Test func itGivesUpAfterTwoTries() {
        var bench = Bench()
        let step7 = bench.focus(Self.quiet, outcome: .unconfirmed, reaches: false)
        #expect(step7 == nil)
        let step8 = bench.focus(Self.quiet, outcome: .unconfirmed, reaches: false, at: Self.t0 + 5)
        #expect(step8 == nil)
        #expect(bench.writes == 1)
        let step9 = bench.focus(Self.quiet, outcome: .unconfirmed, reaches: false, at: Self.t0 + 61)
        #expect(step9 == .notSet(Self.quiet))
        bench.focus(Self.quiet, at: Self.t0 + 200)
        #expect(bench.writes == 2)
    }

    @Test func aRefusalIsSaid() {
        var bench = Bench()
        let step10 = bench.focus(Self.quiet, outcome: .refused, reaches: false)
        #expect(step10 == .notSet(Self.quiet))
        bench.focus(Self.quiet, at: Self.t0 + 100)
        #expect(bench.writes == 1)
    }

    /// Putting back waits for the pump however long, and needs no word from iOS; a set not sent in time is dropped.
    @Test func itWaitsForThePump() {
        var bench = Bench()
        bench.focus(Self.quiet, ready: false)
        #expect(bench.planner.isPending)
        bench.focus(PumpSoundsAsk(), ready: false)
        #expect(!bench.planner.isPending && bench.writes == 0, "never sent after its Focus")
        bench.focus(Self.quiet)
        bench.focus(PumpSoundsAsk(), ready: false)
        #expect(bench.pump != Self.own && bench.planner.isPending)
        let step11 = bench.focus(PumpSoundsAsk(), at: Self.t0 + 6 * 3600)
        #expect(step11 == .putBack)
        #expect(bench.pump == Self.own)
    }

    /// The Focus ends before a launch knows what the pump offers: the sounds still go back once it does.
    @Test func anEndHeardBeforeThePumpIsKnownIsKept() {
        var bench = Bench()
        bench.focus(Self.quiet)
        let early = bench.planner.update(
            asks: PumpSoundsAsk(), conditions: bench.conditions(offered: false, ready: false), now: Self.t0)
        #expect(early == .nothing && bench.planner.isPending)
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump == Self.own)
    }

    /// A set goes only while iOS has lately said which Focus is on.
    @Test func anOldFocusIsAskedForAgain() {
        var bench = Bench()
        let old = bench.conditions(readAt: Self.t0 - 600)
        let step12 = bench.planner.update(asks: Self.quiet, conditions: old, now: Self.t0)
        #expect(step12 == .readFocus)
        let unknown = bench.conditions(readAt: nil)
        let step13 = bench.planner.update(asks: Self.quiet, conditions: unknown, now: Self.t0)
        #expect(step13 == .readFocus)
    }

    /// The Focus ends while its write waits: it isn't sent.
    @Test func aWriteNoLongerWantedIsntSent() {
        var bench = Bench()
        guard
            case .send(let send) = bench.planner.update(asks: Self.quiet, conditions: bench.conditions(), now: Self.t0)
        else {
            Issue.record("no write")
            return
        }
        _ = bench.planner.update(asks: PumpSoundsAsk(), conditions: bench.conditions(), now: Self.t0)
        let step14 = bench.planner.willSend(send, over: bench.pump)
        #expect(!step14)
        let step15 = bench.planner.sent(send, result: PumpSoundsAutomationResult(.notSent), now: Self.t0)
        #expect(step15 == nil)
        #expect(!bench.planner.isPending && !bench.planner.holdsChanges)
    }

    /// Off sets nothing, and turning it off puts back what a Focus changed.
    @Test func turningItOffPutsBack() {
        var bench = Bench()
        bench.focus(Self.quiet, enabled: false)
        #expect(bench.writes == 0 && !bench.planner.isPending)
        bench.focus(Self.quiet)
        #expect(bench.pump != Self.own)
        bench.focus(Self.quiet, enabled: false)
        #expect(bench.pump == Self.own)
    }

    /// No answer from iOS is told only while a Focus's sounds are on the pump and none has been seen to end.
    @Test func noAnswerIsToldOnlyWithSoundsOnThePump() {
        var bench = Bench()
        #expect(bench.planner.unanswered() == nil)
        bench.focus(Self.quiet)
        #expect(bench.planner.unanswered() == .focusUnanswered)
        bench.focus(PumpSoundsAsk())
        #expect(bench.planner.unanswered() == nil)
    }

    /// Another pump gets nothing from the last one's Focus, nor its late answer.
    @Test func anotherPumpStartsAfresh() {
        var bench = Bench()
        guard
            case .send(let send) = bench.planner.update(asks: Self.quiet, conditions: bench.conditions(), now: Self.t0)
        else {
            Issue.record("no write")
            return
        }
        _ = bench.planner.willSend(send, over: bench.pump)
        bench.planner = bench.planner.forgettingThePump()
        let step16 = bench.planner.sent(send, result: PumpSoundsAutomationResult(.done, read: bench.pump), now: Self.t0)
        #expect(step16 == nil)
        #expect(!bench.planner.holdsChanges)
        bench.focus(Self.quiet)
        bench.focus(PumpSoundsAsk())
        #expect(bench.writes == 0)
    }

    /// A value past the pump's named sounds couldn't be put back, so it is left.
    @Test func anUnknownSoundIsLeft() {
        var bench = Bench()
        bench.pump.sounds.alerts = 4
        bench.focus(Self.quiet)
        #expect(bench.pump.sounds.alerts == 4 && bench.pump.sounds.alarms == 2)
    }

    // MARK: Putting back that is overdue

    private static let late = t0 + ControlIQFocusPlanner.stopNoticeAfter
    private static let check = late - ControlIQFocusPlanner.overdueToldAhead

    /// A Focus's sounds on the pump, then its end with the pump out of reach.
    private func leftWaiting() -> Bench {
        var bench = Bench()
        bench.focus(Self.quiet)
        bench.focus(PumpSoundsAsk(), ready: false)
        return bench
    }

    /// The OS holds a notice from the end of the Focus; faBolus tells it once, just before, and it goes once the
    /// sounds are back.
    @Test func puttingBackThatWaitsIsToldOnce() {
        var bench = leftWaiting()
        #expect(bench.planner.overdueNotice == .scheduled(Self.late) && bench.planner.overdueCheckAt == Self.check)
        let early = bench.planner.tellOverdue(waiting: .notConnected, now: Self.check - 1)
        #expect(early == nil)
        let told = bench.planner.tellOverdue(waiting: .notConnected, now: Self.check)
        #expect(told == .putBackOverdue(.notConnected) && told?.isFailure == false)
        #expect(bench.planner.overdueNotice == .told(.notConnected) && bench.planner.overdueCheckAt == nil)
        let again = bench.planner.tellOverdue(waiting: .notConnected, now: Self.late + 600)
        #expect(again == nil)
        let back = bench.focus(PumpSoundsAsk(), at: Self.late + 900)
        #expect(back == .putBack && bench.planner.overdueNotice == nil)
    }

    /// Looked at only after the OS's notice showed: told in the logbook, that notice kept, across relaunches too.
    @Test func aRelaunchNeitherLosesNorRepeatsIt() throws {
        func relaunched(_ planner: PumpSoundsFocusPlanner) throws -> PumpSoundsFocusPlanner {
            try JSONDecoder().decode(PumpSoundsFocusPlanner.self, from: JSONEncoder().encode(planner)).relaunched()
        }
        var bench = leftWaiting()
        bench.planner = try relaunched(bench.planner)
        #expect(bench.planner.overdueNotice == .scheduled(Self.late))
        let told = bench.planner.tellOverdue(waiting: nil, now: Self.late + 1)
        #expect(told == .putBackOverdue(nil))
        #expect(bench.planner.overdueNotice == .scheduled(Self.late))
        bench.planner = try relaunched(bench.planner)
        let again = bench.planner.tellOverdue(waiting: nil, now: Self.late + 2)
        #expect(again == nil && bench.planner.overdueNotice == .scheduled(Self.late))
    }

    /// A set that waits is never overdue, nor the end of a Focus whose sounds never reached the pump.
    @Test func onlyPuttingBackIsOverdue() {
        var bench = Bench()
        bench.focus(Self.quiet, ready: false)
        #expect(bench.planner.isPending && bench.planner.overdueNotice == nil && bench.planner.overdueCheckAt == nil)
        bench.focus(PumpSoundsAsk(), ready: false)
        #expect(bench.planner.overdueNotice == nil)
    }

    /// Refused, or held back after faBolus was about to send it: the pump kept its own, so the end owes nothing.
    @Test(arguments: [PumpSoundsAutomationOutcome.refused, .notSent])
    func aSetThatNeverTookOwesNothing(_ outcome: PumpSoundsAutomationOutcome) {
        var bench = Bench()
        guard
            case .send(let send) = bench.planner.update(asks: Self.quiet, conditions: bench.conditions(), now: Self.t0)
        else {
            Issue.record("no write")
            return
        }
        let wanted = bench.planner.willSend(send, over: Self.own)
        #expect(wanted)
        let result = PumpSoundsAutomationResult(outcome, read: Self.own, after: outcome == .refused ? Self.own : nil)
        _ = bench.planner.sent(send, result: result, now: Self.t0)
        #expect(!bench.planner.holdsChanges)
        bench.focus(PumpSoundsAsk(), ready: false)
        #expect(bench.planner.overdueNotice == nil && !bench.planner.isPending)
    }

    /// Refused as a whole, but the pump kept one of the sounds: that one is still owed.
    @Test func whatThePumpKeptInPartIsOwed() {
        var bench = Bench()
        guard
            case .send(let send) = bench.planner.update(asks: Self.quiet, conditions: bench.conditions(), now: Self.t0)
        else {
            Issue.record("no write")
            return
        }
        _ = bench.planner.willSend(send, over: Self.own)
        bench.pump.sounds.alerts = 3
        let result = PumpSoundsAutomationResult(.refused, read: Self.own, after: bench.pump)
        let report = bench.planner.sent(send, result: result, now: Self.t0)
        #expect(report == .notSet(Self.quiet))
        bench.focus(PumpSoundsAsk(), ready: false)
        #expect(bench.planner.overdueNotice == .scheduled(Self.late))
        bench.focus(PumpSoundsAsk())
        #expect(bench.pump == Self.own)
    }

    /// Wanted again, made the user's own, or on a pump since changed: no longer overdue.
    @Test func whatNoLongerWaitsIsDropped() {
        var wanted = leftWaiting()
        wanted.focus(Self.quiet, ready: false)
        #expect(wanted.planner.overdueNotice == nil)
        wanted.focus(PumpSoundsAsk(), ready: false, at: Self.t0 + 60)
        #expect(wanted.planner.overdueNotice == .scheduled(Self.late + 60), "a new end has its own time")

        var users = leftWaiting()
        users.planner.userChanged(PumpSoundsAsk(sounds: [.alerts: .beep]))
        #expect(users.planner.overdueNotice != nil, "the others still wait")
        users.planner.userChanged(PumpSoundsAsk(sounds: [.alarms: .beep], cgm: .normal))
        #expect(users.planner.overdueNotice == nil)

        #expect(leftWaiting().planner.forgettingThePump().overdueNotice == nil)
    }

    /// Another Focus that leaves alone what the first set: that still waits, from the first's end.
    @Test func anotherFocusDoesntHideWhatWaits() {
        var bench = leftWaiting()
        let other = PumpSoundsAsk(sounds: [.reminders: .vibrate])
        bench.focus(other, ready: false, at: Self.t0 + 300)
        #expect(bench.planner.overdueNotice == .scheduled(Self.late))
        bench.focus(other)
        #expect(bench.pump.sounds.alerts == 0 && bench.planner.overdueNotice == nil)
    }

    /// Given up, before or after the notice: that is told on its own, with nothing overdue left beside it.
    @Test(arguments: [false, true]) func givenUpIsntOverdue(_ toldFirst: Bool) {
        var bench = leftWaiting()
        if toldFirst { _ = bench.planner.tellOverdue(waiting: .notConnected, now: Self.check) }
        let report = bench.focus(PumpSoundsAsk(), outcome: .refused, reaches: false)
        #expect(report == .notPutBack)
        #expect(bench.planner.overdueNotice == nil && bench.planner.overdueCheckAt == nil)
        let told = bench.planner.tellOverdue(waiting: nil, now: Self.late)
        #expect(told == nil)
    }

    /// A write out at the check is told by its answer; one that settled nothing is told then, not lost.
    @Test func aWriteOutAtTheCheckIsToldAfterIt() {
        var bench = leftWaiting()
        guard
            case .send(let send) = bench.planner.update(
                asks: PumpSoundsAsk(), conditions: bench.conditions(), now: Self.check)
        else {
            Issue.record("no write")
            return
        }
        #expect(bench.planner.overdueCheckAt == nil && bench.planner.overdueNotice == .scheduled(Self.late))
        let during = bench.planner.tellOverdue(waiting: nil, now: Self.check)
        #expect(during == nil)
        _ = bench.planner.sent(send, result: PumpSoundsAutomationResult(.notRead), now: Self.check + 10)
        let after = bench.planner.tellOverdue(waiting: .notConnected, now: Self.check + 10)
        #expect(after == .putBackOverdue(.notConnected))
    }

    @Test func theSummaryNamesEachKind() {
        #expect(Self.quiet.summary == "Pump alarms: Low beep. Pump alerts: Vibrate. CGM alerts: Soft beep")
    }
}
