import Foundation
import Testing
@testable import faBolusCore

/// Exercise and Sleep following a Focus: started while the Focus lasts and the Actions switch's checks pass,
/// never after it ends; stopped only when faBolus started it; the pump's report settles each write, with one more
/// try when it says a write didn't take; and what to tell at each step.
@Suite struct ControlIQFocusTests {
    typealias P = ControlIQFocusPlanner

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let sleepOn = P.Asks(sleep: true)
    private let none = P.Asks()

    /// The app's state: connected, open, the Focus read at `focusRead`, the pump reporting `activity` as read at
    /// `readAt`.
    private func ready(
        _ activity: ControlIQActivity? = .normal, readAt: TimeInterval = 0, waiting: P.Waiting? = nil,
        focusRead: TimeInterval? = 0, offered: Bool = true, enabled: Bool = true, scheduleOn: Bool = false,
        scheduleRuns: Bool = false
    ) -> P.Conditions {
        P.Conditions(
            offered: offered, enabled: enabled, activity: activity, readAt: t0.addingTimeInterval(readAt),
            waiting: waiting, focusReadAt: focusRead.map { at($0) }, scheduleOn: scheduleOn,
            scheduleRunsNow: scheduleRuns)
    }

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func change(_ outcome: PumpWriteOutcome, _ after: ControlIQActivity?) -> ControlIQActivityChange {
        ControlIQActivityChange(outcome: outcome, after: after.map { ControlIQStatus(isEnabled: true, activity: $0) })
    }

    private func kinds(_ step: P.Step) -> [P.Report.Kind] { step.reports.map(\.kind) }

    /// The write's answer, with the app as `ready()` (a report from before it) unless said otherwise.
    private func answer(
        _ p: inout P, _ send: P.Send, _ outcome: PumpWriteOutcome, _ after: ControlIQActivity?, now: TimeInterval
    ) -> P.Step {
        p.sent(send, change: change(outcome, after), conditions: ready(), now: at(now))
    }

    @Test func aFocusStartsSleepAndStopsWhatItStarted() {
        var p = P()
        let step = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        #expect(step.send == P.Send(.sleep, on: true))
        #expect(step.reports.isEmpty)
        let started = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        #expect(kinds(started) == [.started])
        #expect(started.send == nil)
        #expect(p.startedByFocus(.sleep))
        // The pump's later reports change nothing while the Focus lasts.
        #expect(p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 3), now: at(4)) == P.Step())
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 3), now: at(5))
        #expect(off.send == P.Send(.sleep, on: false))
        let stopped = answer(&p, .init(.sleep, on: false), .accepted, .normal, now: 6)
        #expect(kinds(stopped) == [.stopped])
        #expect(!p.startedByFocus(.sleep) && p.pending(.sleep) == nil)
    }

    /// A Sleep the user (or a schedule) started before the Focus is left alone, then and when the Focus ends.
    @Test func sleepAlreadyOnIsLeftAlone() {
        var p = P()
        let step = p.update(asks: sleepOn, conditions: ready(.sleep), now: at(1))
        #expect(step.send == nil)
        #expect(kinds(step) == [.alreadyOn])
        #expect(!p.startedByFocus(.sleep))
        #expect(p.update(asks: none, conditions: ready(.sleep), now: at(2)) == P.Step())
    }

    /// One faBolus started and the user stopped by hand isn't stopped again, nor started again, by the Focus.
    @Test func endedByHandIsNoLongerFaBolussToStop() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        #expect(p.update(asks: sleepOn, conditions: ready(.normal, readAt: 10), now: at(11)) == P.Step())
        #expect(!p.startedByFocus(.sleep))
        #expect(p.update(asks: none, conditions: ready(.normal, readAt: 10), now: at(12)) == P.Step())
    }

    /// Not connected, or a check failing: the wish waits, said once, and goes when the check passes.
    @Test func aWishWaitsForTheChecksAndIsToldOnce() {
        var p = P()
        let first = p.update(asks: sleepOn, conditions: ready(waiting: .notConnected), now: at(1))
        #expect(first.send == nil)
        #expect(kinds(first) == [.waiting(.notConnected)])
        let again = p.update(asks: sleepOn, conditions: ready(waiting: .closed(.noCGMSession)), now: at(2))
        #expect(again == P.Step())
        #expect(p.pending(.sleep) == true)
        let goes = p.update(asks: sleepOn, conditions: ready(), now: at(3))
        #expect(goes.send == P.Send(.sleep, on: true))
    }

    /// A bolus holds a wish back, said once; a change not settled yet holds it back unsaid, as the next read settles it.
    @Test func aBolusOrAnUnsettledChangeHoldsAWish() {
        var p = P()
        #expect(p.update(asks: sleepOn, conditions: ready(waiting: .busy), now: at(1)) == P.Step())
        let bolus = p.update(asks: sleepOn, conditions: ready(waiting: .bolus), now: at(2))
        #expect(bolus.send == nil && kinds(bolus) == [.waiting(.bolus)])
        #expect(p.update(asks: sleepOn, conditions: ready(waiting: .bolus), now: at(3)) == P.Step())
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(4)).send == P.Send(.sleep, on: true))
    }

    /// Turned off in faBolus with a start out: how it ended is told, as a logbook entry alone, and nothing follows it.
    @Test(arguments: [PumpWriteOutcome.accepted, .unconfirmed, .refused])
    func aWriteOutAsItIsTurnedOffIsStillTold(_ outcome: PumpWriteOutcome) {
        var p = P()
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(1)).send == P.Send(.sleep, on: true))
        #expect(p.update(asks: sleepOn, conditions: ready(enabled: false), now: at(2)) == P.Step())
        #expect(p.update(asks: sleepOn, conditions: ready(enabled: false), now: at(3)) == P.Step())
        let told = p.sent(
            .init(.sleep, on: true), change: change(outcome, nil), conditions: ready(enabled: false), now: at(4))
        #expect(kinds(told) == [.turnedOffMeanwhile(outcome)] && told.send == nil)
        #expect(told.reports.allSatisfy { !$0.isFailure })
        #expect(!p.startedByFocus(.sleep) && p.pending(.sleep) == nil)
        #expect(p.update(asks: none, conditions: ready(.sleep, readAt: 5), now: at(6)) == P.Step())
    }

    /// One that never reached the pump has nothing to tell.
    @Test func aWriteNotSentAsItIsTurnedOffIsntTold() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = p.update(asks: sleepOn, conditions: ready(enabled: false), now: at(2))
        #expect(
            p.sent(
                .init(.sleep, on: true), change: change(.notSent, nil), conditions: ready(enabled: false), now: at(3))
                == P.Step())
    }

    /// A start still waiting when the Focus ends is dropped, and said so; nothing is sent afterwards.
    @Test func neverAfterTheFocusEnded() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(waiting: .notConnected), now: at(1))
        let ended = p.update(asks: none, conditions: ready(waiting: .notConnected), now: at(2))
        #expect(kinds(ended) == [.dropped])
        #expect(p.pending(.sleep) == nil)
        #expect(p.update(asks: none, conditions: ready(), now: at(3)) == P.Step())
    }

    /// A start saved by an earlier process waits, untold, until iOS says which Focus is on, and the app is asked to
    /// ask it.
    @Test func aStartWaitsUntilTheFocusIsKnown() {
        var p = P()
        let unknown = p.update(asks: sleepOn, conditions: ready(focusRead: nil), now: at(1))
        #expect(unknown == P.Step(needsFocusRead: true))
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(2)).send == P.Send(.sleep, on: true))
    }

    /// A start that waited for the pump longer than iOS's last word counts goes only once iOS says again that the
    /// Focus is on; a Focus found ended by then drops it.
    @Test func aLateStartAsksIOSAgain() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(waiting: .notConnected), now: at(1))
        let late = p.update(asks: sleepOn, conditions: ready(), now: at(1000))
        #expect(late == P.Step(needsFocusRead: true))
        #expect(p.update(asks: sleepOn, conditions: ready(focusRead: 1000), now: at(1001)).send != nil)

        var q = P()
        _ = q.update(asks: sleepOn, conditions: ready(waiting: .notConnected), now: at(1))
        _ = q.update(asks: sleepOn, conditions: ready(), now: at(1000))
        let ended = q.update(asks: none, conditions: ready(focusRead: 1000), now: at(1001))
        #expect(kinds(ended) == [.dropped] && ended.send == nil)
    }

    /// A stop doesn't wait for the Focus to be known: it follows an edge this process saw.
    @Test func aStopDoesntWaitForTheFocusToBeKnown() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 3, focusRead: nil), now: at(4))
        #expect(off.send == P.Send(.sleep, on: false))
    }

    /// A Shortcut stops a Sleep whose Focus start went unanswered: the Focus doesn't start it again on the next
    /// report, nor stop anything when it ends.
    @Test func aShortcutsStopIsntUndoneByTheFocus() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .unconfirmed, nil, now: 2)
        p.userChanged(.sleep, on: false)
        #expect(p.update(asks: sleepOn, conditions: ready(.normal, readAt: 5), now: at(6)) == P.Step())
        #expect(p.pending(.sleep) == nil && !p.startedByFocus(.sleep))
        #expect(p.update(asks: none, conditions: ready(.normal, readAt: 5), now: at(7)).send == nil)
    }

    /// A Shortcut starts Sleep while the ended Focus's stop is unanswered: the stop isn't sent again, and the
    /// Sleep is the user's.
    @Test func aShortcutsStartIsntUndoneByTheFocus() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 3), now: at(4))
        #expect(off.send == P.Send(.sleep, on: false))
        _ = answer(&p, .init(.sleep, on: false), .unconfirmed, nil, now: 5)
        p.userChanged(.sleep, on: true)
        #expect(p.update(asks: none, conditions: ready(.sleep, readAt: 8), now: at(9)) == P.Step())
        #expect(p.pending(.sleep) == nil && !p.startedByFocus(.sleep))
    }

    /// The pump refused: given up and said so.
    @Test func aRefusalIsGivenUp() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        let refused = answer(&p, .init(.sleep, on: true), .refused, .normal, now: 2)
        #expect(kinds(refused) == [.refused])
        #expect(refused.send == nil && p.pending(.sleep) == nil)
    }

    /// An unanswered write is settled by the next report after it: sent once more if it didn't take, then given up.
    @Test func anUnconfirmedWriteIsTriedOnceMore() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(readAt: 0), now: at(1))
        let unanswered = answer(&p, .init(.sleep, on: true), .unconfirmed, nil, now: 2)
        #expect(unanswered == P.Step())
        // A report from before the write says nothing about it.
        #expect(p.update(asks: sleepOn, conditions: ready(.normal, readAt: 0), now: at(3)) == P.Step())
        let retry = p.update(asks: sleepOn, conditions: ready(.normal, readAt: 5), now: at(6))
        #expect(retry.send == P.Send(.sleep, on: true))
        let second = answer(&p, .init(.sleep, on: true), .accepted, .normal, now: 7)
        #expect(kinds(second) == [.notConfirmed])
        #expect(second.send == nil && p.pending(.sleep) == nil)
    }

    /// A start given up as not confirmed that a later report shows on is faBolus's after all, while the Focus
    /// lasts; when the Focus ends first, it is stopped in case it took.
    @Test func aStartGivenUpThatTookIsFaBolussOrStopped() {
        func givenUp() -> P {
            var p = P()
            _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
            _ = answer(&p, .init(.sleep, on: true), .accepted, .normal, now: 2)
            let second = answer(&p, .init(.sleep, on: true), .accepted, .normal, now: 3)
            #expect(kinds(second) == [.notConfirmed])
            return p
        }
        var p = givenUp()
        let late = p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 5), now: at(6))
        #expect(kinds(late) == [.started])
        #expect(p.startedByFocus(.sleep))
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 5), now: at(7))
        #expect(off.send == P.Send(.sleep, on: false))

        var q = givenUp()
        let ended = q.update(asks: none, conditions: ready(.normal, readAt: 0), now: at(4))
        #expect(ended.send == P.Send(.sleep, on: false))

        // A report showing it off after the give-up settles it: nothing is faBolus's.
        var r = givenUp()
        #expect(r.update(asks: sleepOn, conditions: ready(.normal, readAt: 5), now: at(6)) == P.Step())
        #expect(r.update(asks: sleepOn, conditions: ready(.sleep, readAt: 7), now: at(8)) == P.Step())
        #expect(!r.startedByFocus(.sleep))
    }

    /// A report read while the write waited its turn is from before it, though it came after the write was
    /// decided: it doesn't spend the retry.
    @Test func aReportFromWhileTheWriteWaitedSaysNothing() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, nil, now: 5)
        #expect(p.update(asks: sleepOn, conditions: ready(.normal, readAt: 3), now: at(6)) == P.Step())
        #expect(p.update(asks: sleepOn, conditions: ready(.normal, readAt: 7), now: at(8)).send != nil)
    }

    /// An unanswered write that did take is counted as faBolus's: stopped when the Focus ends.
    @Test func anUnconfirmedWriteThatTookIsFaBoluss() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(readAt: 0), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .unconfirmed, nil, now: 2)
        let took = p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 5), now: at(6))
        #expect(kinds(took) == [.started])
        #expect(p.startedByFocus(.sleep))
    }

    /// Nothing reached the pump: it waits for the checks again with its tries as they were.
    @Test func notSentWaitsWithoutSpendingATry() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        let notSent = p.sent(
            .init(.sleep, on: true), change: change(.notSent, nil), conditions: ready(waiting: .notConnected),
            now: at(2))
        #expect(kinds(notSent) == [.waiting(.notConnected)])
        _ = p.update(asks: sleepOn, conditions: ready(readAt: 3), now: at(4))
        let late = answer(&p, .init(.sleep, on: true), .accepted, .normal, now: 5)
        // The first real try didn't take: one more goes.
        #expect(late.send == P.Send(.sleep, on: true))
    }

    /// The session held a write back though the app's checks passed: it isn't sent again until the next update.
    @Test func notSentWithTheChecksPassingWaitsForTheNextUpdate() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        let notSent = p.sent(.init(.sleep, on: true), change: change(.notSent, nil), conditions: ready(), now: at(2))
        #expect(notSent == P.Step())
        #expect(!p.isSending && p.pending(.sleep) == true)
        #expect(p.update(asks: sleepOn, conditions: ready(readAt: 3), now: at(4)).send == P.Send(.sleep, on: true))
    }

    /// A Focus back on before the stop for the last one went: what faBolus started stays faBolus's, with no
    /// notice saying it will be left on, and is stopped when this Focus ends.
    @Test func aFocusBackOnBeforeTheStopKeepsItFaBoluss() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        _ = p.update(asks: none, conditions: ready(.sleep, readAt: 2, waiting: .notConnected), now: at(3))
        #expect(p.pending(.sleep) == false)
        let back = p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 4), now: at(5))
        #expect(back == P.Step())
        #expect(p.startedByFocus(.sleep) && p.pending(.sleep) == nil)
        #expect(
            p.update(asks: none, conditions: ready(.sleep, readAt: 4), now: at(6)).send == P.Send(.sleep, on: false))
    }

    /// The Focus ends while a start is out: if it took, it is stopped.
    @Test func aFocusEndingWhileAStartIsOutStopsItIfItTook() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        #expect(p.isSending)
        #expect(p.update(asks: none, conditions: ready(), now: at(2)) == P.Step())
        let took = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 3)
        #expect(took.send == P.Send(.sleep, on: false))
        #expect(took.reports.isEmpty)
    }

    /// The Focus goes off and on again while a start is out, and the start takes: it is faBolus's, said started
    /// and never "already on", and stopped when the Focus ends.
    @Test func aFocusOffAndOnWhileAStartIsOutKeepsItFaBoluss() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        #expect(p.update(asks: none, conditions: ready(), now: at(2)) == P.Step())
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(3)) == P.Step())
        let took = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 4)
        #expect(kinds(took) == [.started])
        #expect(p.startedByFocus(.sleep))
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 4), now: at(5))
        #expect(off.send == P.Send(.sleep, on: false))
    }

    /// The Focus ends inside a night one of the pump's schedules runs: Sleep is left on for it, and is no longer
    /// faBolus's. That posts a notice, since nothing else would say Sleep was left on if the pump doesn't end it with
    /// the schedule. A stop still waiting when such a night begins is dropped the same way.
    @Test func aSleepTheScheduleNowRunsIsLeftOn() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 2, scheduleRuns: true), now: at(3))
        #expect(off.send == nil)
        #expect(kinds(off) == [.leftForSchedule])
        #expect(off.reports[0].isFailure)
        #expect(!p.startedByFocus(.sleep) && p.pending(.sleep) == nil)

        var q = P()
        _ = q.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&q, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        _ = q.update(asks: none, conditions: ready(.sleep, readAt: 2, waiting: .notConnected), now: at(3))
        #expect(q.pending(.sleep) == false)
        let night = q.update(asks: none, conditions: ready(.sleep, readAt: 2, scheduleRuns: true), now: at(4))
        #expect(night.send == nil && kinds(night) == [.leftForSchedule])
    }

    /// faBolus's Sleep running, and the Focus ended at 3 s with the pump out of reach.
    private func stopWaiting() -> P {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        let off = p.update(asks: none, conditions: away, now: at(3))
        #expect(kinds(off) == [.waiting(.notConnected)])
        return p
    }

    private var away: P.Conditions { ready(.sleep, readAt: 2, waiting: .notConnected) }

    /// When the app looks again for a stop left waiting: `overdueToldAhead` before the OS-held notice's time.
    private var check: TimeInterval { 3 + P.stopNoticeAfter - P.overdueToldAhead }

    /// A stop still waiting `stopNoticeAfter` after its Focus ended is told once, as a failure, by the app shortly
    /// before the OS-held notice's time, its own notice taking that one's place until the stop settles; the stop
    /// still goes once the pump can take it.
    @Test func aStopStillWaitingLongAfterTheFocusIsTold() throws {
        var p = stopWaiting()
        #expect(p.overdueCheckAt == at(check))
        #expect(p.overdueNotice(.sleep) == .scheduled(at(3 + P.stopNoticeAfter)))
        #expect(p.update(asks: none, conditions: away, now: at(check - 1)) == P.Step())
        let late = p.update(asks: none, conditions: away, now: at(check))
        #expect(kinds(late) == [.stopOverdue(.notConnected)])
        #expect(late.send == nil && late.reports[0].isFailure && !late.reports[0].on)
        #expect(p.overdueCheckAt == nil)
        #expect(p.overdueNotice(.sleep) == .told(.notConnected))
        #expect(try JSONDecoder().decode(P.self, from: JSONEncoder().encode(p)) == p)
        #expect(p.update(asks: none, conditions: away, now: at(4000)) == P.Step())
        let back = p.update(asks: none, conditions: ready(.sleep, readAt: 3990), now: at(4001))
        #expect(back.send == P.Send(.sleep, on: false))
        #expect(p.overdueNotice(.sleep) == .told(.notConnected))
        let stopped = answer(&p, .init(.sleep, on: false), .accepted, .normal, now: 4002)
        #expect(kinds(stopped) == [.stopped])
        #expect(p.overdueNotice(.sleep) == nil)
    }

    /// Looked at only once the OS-held notice's time has passed, a stop still waiting is told for the logbook
    /// alone: the OS's notice has told the user, and stays the one held until the stop no longer waits.
    @Test func aStopFoundOverdueAfterTheOSNoticeKeepsThatNotice() {
        var p = stopWaiting()
        let due = at(3 + P.stopNoticeAfter)
        let late = p.update(asks: none, conditions: away, now: due.addingTimeInterval(600))
        #expect(kinds(late) == [.stopOverdue(.notConnected)])
        #expect(p.overdueNotice(.sleep) == .scheduled(due))
        #expect(p.overdueCheckAt == nil)
        #expect(p.update(asks: none, conditions: away, now: at(5000)) == P.Step())
        let back = p.update(asks: none, conditions: ready(.sleep, readAt: 5000), now: at(5001))
        #expect(back.send == P.Send(.sleep, on: false))
        _ = answer(&p, .init(.sleep, on: false), .accepted, .normal, now: 5002)
        #expect(p.overdueNotice(.sleep) == nil)
    }

    /// A stop that goes within `stopNoticeAfter` says nothing more, nor does one a sleep schedule's night takes over.
    @Test func aStopInTimeOrLeftForTheScheduleIsntOverdue() {
        var p = stopWaiting()
        let goes = p.update(asks: none, conditions: ready(.sleep, readAt: 100), now: at(101))
        #expect(goes.send == P.Send(.sleep, on: false))
        let stopped = answer(&p, .init(.sleep, on: false), .accepted, .normal, now: 102)
        #expect(kinds(stopped) == [.stopped])
        #expect(p.overdueCheckAt == nil && p.overdueNotice(.sleep) == nil)
        #expect(p.update(asks: none, conditions: ready(readAt: 2000), now: at(2001)) == P.Step())

        var q = stopWaiting()
        let night = q.update(
            asks: none, conditions: ready(.sleep, readAt: 2, waiting: .notConnected, scheduleRuns: true), now: at(4))
        #expect(kinds(night) == [.leftForSchedule])
        #expect(q.overdueCheckAt == nil && q.overdueNotice(.sleep) == nil)
        #expect(q.update(asks: none, conditions: away, now: at(3 + P.stopNoticeAfter)) == P.Step())
    }

    /// A stop going as its check falls due isn't told, nor looked at again while its write is out; held back by
    /// the session after all, it waits again and is.
    @Test func aStopGoingAsItFallsDueIsntTold() {
        var p = stopWaiting()
        let goes = p.update(asks: none, conditions: ready(.sleep, readAt: check - 3), now: at(check))
        #expect(goes.send == P.Send(.sleep, on: false) && goes.reports.isEmpty)
        #expect(p.overdueCheckAt == nil)
        let held = p.sent(.init(.sleep, on: false), change: change(.notSent, nil), conditions: away, now: at(check + 1))
        #expect(kinds(held) == [.stopOverdue(.notConnected)])
        #expect(p.overdueNotice(.sleep) == .told(.notConnected))
    }

    /// A stop whose write is out at its check, then answered with nothing sure as the pump drops, has as long again
    /// to settle: its notice moves to then, never to a time that has passed, and it is told once if it never does.
    @Test func aStopOutAtItsCheckHasAsLongAgainToSettle() {
        var p = stopWaiting()
        let goes = p.update(asks: none, conditions: ready(.sleep, readAt: check - 3), now: at(check - 2))
        #expect(goes.send == P.Send(.sleep, on: false))
        #expect(p.update(asks: none, conditions: away, now: at(check)) == P.Step())
        #expect(p.overdueCheckAt == nil)
        let answered = p.sent(
            .init(.sleep, on: false), change: change(.unconfirmed, nil), conditions: away, now: at(check + 3))
        #expect(answered == P.Step())
        #expect(p.pending(.sleep) == false)
        let due = check + 3 + P.stopNoticeAfter
        #expect(p.overdueNotice(.sleep) == .scheduled(at(due)))
        #expect(p.overdueCheckAt == at(due - P.overdueToldAhead))
        #expect(p.update(asks: none, conditions: away, now: at(check + 60)) == P.Step())
        let told = p.update(asks: none, conditions: away, now: at(due - P.overdueToldAhead))
        #expect(kinds(told) == [.stopOverdue(.notConnected)])
        #expect(p.overdueCheckAt == nil)
        #expect(p.update(asks: none, conditions: away, now: at(check + 3600)) == P.Step())
    }

    /// The notice held for each activity's stop: its own, only while that stop waits.
    @Test func eachWaitingStopHasItsOwnOverdueNotice() {
        var p = stopWaiting()
        #expect(p.overdueNotice(.sleep) == .scheduled(at(3 + P.stopNoticeAfter)))
        #expect(p.overdueNotice(.exercise) == nil)
        // The Focus back on wants no stop.
        var back = p
        _ = back.update(asks: sleepOn, conditions: away, now: at(10))
        #expect(back.overdueNotice(.sleep) == nil && back.overdueCheckAt == nil)
        // Sleep found ended: nothing to stop.
        var ended = p
        let found = ended.update(asks: none, conditions: ready(readAt: 20), now: at(21))
        #expect(kinds(found) == [.alreadyOff])
        #expect(ended.overdueNotice(.sleep) == nil)
        #expect(p.forgettingThePump().overdueNotice(.sleep) == nil)
        // Told by the app before the OS's time: its own notice takes the OS-held one's place.
        _ = p.update(asks: none, conditions: away, now: at(check))
        #expect(p.overdueNotice(.sleep) == .told(.notConnected))
    }

    /// A stop wished again with no new Focus edge (a start given up, its stop refused, then a read showing it on
    /// long after) has no overdue time: one from the old ending would be overdue at once, with a wrong time.
    @Test func aStopWishedAgainLaterHasNoOldOverdueTime() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, nil, now: 2)
        let off = p.update(asks: none, conditions: ready(), now: at(3))
        #expect(off.send == P.Send(.sleep, on: false))
        let refused = answer(&p, .init(.sleep, on: false), .refused, nil, now: 4)
        #expect(kinds(refused) == [.refused])
        #expect(p.pending(.sleep) == nil && p.overdueNotice(.sleep) == nil)
        let later = p.update(asks: none, conditions: ready(.sleep, readAt: 1000, waiting: .notConnected), now: at(1001))
        #expect(kinds(later) == [.waiting(.notConnected)])
        #expect(p.pending(.sleep) == false)
        #expect(p.overdueNotice(.sleep) == nil && p.overdueCheckAt == nil)
        #expect(p.update(asks: none, conditions: away, now: at(5000)) == P.Step())
    }

    /// Exercise started by hand runs: a Sleep Focus doesn't end it, sends nothing and says why.
    @Test func anActivityStartedByHandIsntEnded() {
        var p = P()
        let step = p.update(asks: sleepOn, conditions: ready(.exercise), now: at(1))
        #expect(step.send == nil)
        #expect(kinds(step) == [.otherOn])
        #expect(step.reports[0].isFailure)
        #expect(p.pending(.sleep) == nil)
        #expect(p.update(asks: none, conditions: ready(.exercise), now: at(2)) == P.Step())
        #expect(ControlIQFocusCopy.body(step.reports[0]).hasPrefix("Exercise is on"))
    }

    /// With no answer from iOS, what to tell: a start waiting, and what faBolus started.
    @Test func whatToTellWhenIOSDoesntAnswer() {
        var p = P()
        #expect(p.unanswered().isEmpty)
        _ = p.update(asks: sleepOn, conditions: ready(focusRead: nil), now: at(1))
        #expect(p.unanswered() == [P.Report(.sleep, on: true, kind: .focusUnanswered)])
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(2))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 3)
        #expect(p.unanswered() == [P.Report(.sleep, on: false, kind: .focusUnanswered)])
        #expect(p.unanswered()[0].isFailure)
    }

    /// The Focus back on while its stop waited its turn: the stop isn't sent, and the pump's last report still
    /// shows Sleep on, so nothing more goes.
    @Test func aStopHeldBackAsTheFocusCameBackKeepsSleep() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        let off = p.update(asks: none, conditions: ready(.sleep, readAt: 3), now: at(4))
        #expect(off.send == P.Send(.sleep, on: false))
        _ = p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 3), now: at(5))
        let held = p.sent(
            .init(.sleep, on: false), change: change(.notSent, nil), conditions: ready(.sleep, readAt: 3), now: at(6))
        #expect(held.send == nil)
        #expect(p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 3), now: at(7)) == P.Step())
        #expect(p.startedByFocus(.sleep) && p.pending(.sleep) == nil)
    }

    /// The Focus ends while a start waits its turn, and the start isn't sent after all: nothing is left to stop.
    @Test func aStartHeldBackAsTheFocusEndedLeavesNothingToStop() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = p.update(asks: none, conditions: ready(), now: at(2))
        #expect(p.pending(.sleep) == false)
        let held = answer(&p, .init(.sleep, on: true), .notSent, nil, now: 3)
        #expect(held == P.Step())
        #expect(p.pending(.sleep) == nil)
    }

    /// While a write is out, nothing else goes and the reports don't settle it.
    @Test func oneWriteAtATime() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        #expect(p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 2), now: at(2)) == P.Step())
        #expect(p.pending(.sleep) == true)
    }

    /// A Focus asking for both is refused, said once, and starts neither.
    @Test func bothAreRefused() {
        var p = P()
        let both = P.Asks(sleep: true, exercise: true)
        let first = p.update(asks: both, conditions: ready(), now: at(1))
        #expect(first.send == nil)
        #expect(kinds(first) == [.bothAsked])
        #expect(p.update(asks: both, conditions: ready(), now: at(2)) == P.Step())
        #expect(p.pending(.sleep) == nil && p.pending(.exercise) == nil)
        // An Exercise its last Focus started is stopped as that Focus ended.
        var q = P()
        _ = q.update(asks: P.Asks(exercise: true), conditions: ready(), now: at(1))
        _ = answer(&q, .init(.exercise, on: true), .accepted, .exercise, now: 2)
        let moved = q.update(asks: both, conditions: ready(.exercise, readAt: 2), now: at(3))
        #expect(kinds(moved) == [.bothAsked])
        #expect(moved.send == P.Send(.exercise, on: false))
    }

    /// Moving from an Exercise Focus to a Sleep one stops Exercise first.
    @Test func stopsGoFirst() {
        var q = P()
        _ = q.update(asks: P.Asks(exercise: true), conditions: ready(), now: at(1))
        _ = answer(&q, .init(.exercise, on: true), .accepted, .exercise, now: 2)
        let moved = q.update(asks: sleepOn, conditions: ready(.exercise, readAt: 2), now: at(3))
        #expect(moved.send == P.Send(.exercise, on: false))
        // The app's copy still shows Exercise: the read after the stop is what counts.
        let stopped = q.sent(
            .init(.exercise, on: false), change: change(.accepted, .normal), conditions: ready(.exercise, readAt: 2),
            now: at(4))
        #expect(kinds(stopped) == [.stopped])
        #expect(stopped.send == P.Send(.sleep, on: true))
    }

    /// A pump managed elsewhere (a t:slim) gets nothing, and an edge it saw isn't acted on later.
    @Test func aPumpNotOfferedGetsNothing() {
        var p = P()
        #expect(p.update(asks: sleepOn, conditions: ready(offered: false), now: at(1)) == P.Step())
        #expect(p.pending(.sleep) == nil)
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(2)) == P.Step())
    }

    /// Off in faBolus, nothing is wished or sent; turned on during a Focus, only the next Focus starts anything.
    @Test func nothingFollowsAFocusUntilTurnedOn() {
        var p = P()
        #expect(p.update(asks: sleepOn, conditions: ready(enabled: false), now: at(1)) == P.Step())
        #expect(p.pending(.sleep) == nil)
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(2)) == P.Step())
        _ = p.update(asks: none, conditions: ready(), now: at(3))
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(4)).send == P.Send(.sleep, on: true))
    }

    /// Turned off while faBolus's Sleep runs: nothing is stopped, and it is the user's from then on.
    @Test func turningItOffLeavesWhatRunsAndForgetsIt() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        #expect(p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 2, enabled: false), now: at(3)) == P.Step())
        #expect(!p.startedByFocus(.sleep))
        _ = p.update(asks: sleepOn, conditions: ready(.sleep, readAt: 2), now: at(4))
        #expect(p.update(asks: none, conditions: ready(.sleep, readAt: 2), now: at(5)) == P.Step())
    }

    /// Another pump: what faBolus started on the last one isn't stopped on it, and the Focus already on starts
    /// nothing on it.
    @Test func anotherPumpStartsWithNothing() {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        _ = answer(&p, .init(.sleep, on: true), .accepted, .sleep, now: 2)
        p = p.forgettingThePump()
        #expect(!p.startedByFocus(.sleep) && p.pending(.sleep) == nil)
        #expect(p.update(asks: sleepOn, conditions: ready(), now: at(3)) == P.Step())
        #expect(p.update(asks: none, conditions: ready(.sleep, readAt: 4), now: at(5)) == P.Step())
    }

    /// A write out when the last process ended is settled by the next report, like one the pump didn't answer.
    @Test func aRelaunchSettlesAWriteThatWasOut() throws {
        var p = P()
        _ = p.update(asks: sleepOn, conditions: ready(), now: at(1))
        let saved = try JSONDecoder().decode(P.self, from: JSONEncoder().encode(p))
        var again = saved.relaunched()
        #expect(!again.isSending)
        #expect(again.update(asks: sleepOn, conditions: ready(.normal, readAt: 0), now: at(2)) == P.Step())
        #expect(again.update(asks: sleepOn, conditions: ready(.normal, readAt: 3), now: at(4)).send != nil)
    }

    /// Only what didn't happen posts a notice.
    @Test func onlyFailuresAreNoticed() {
        let failures: [P.Report.Kind] = [.refused, .notConfirmed, .dropped, .bothAsked, .stopOverdue(nil)]
        let others: [P.Report.Kind] = [.started, .stopped, .alreadyOn, .alreadyOff, .waiting(.notConnected)]
        #expect(failures.allSatisfy { P.Report(.sleep, on: true, kind: $0).isFailure })
        #expect(!others.contains { P.Report(.sleep, on: true, kind: $0).isFailure })
    }

    @Test func theWords() {
        let started = P.Report(.sleep, on: true, kind: .started, scheduleMayEnd: true)
        #expect(ControlIQFocusCopy.title(started) == "Control-IQ Sleep on")
        #expect(ControlIQFocusCopy.body(started).contains("sleep schedule"))
        let waiting = P.Report(.exercise, on: true, kind: .waiting(.closed(.controlIQOff)))
        #expect(ControlIQFocusCopy.title(waiting) == "Control-IQ Exercise waiting")
        #expect(
            ControlIQFocusCopy.body(waiting)
                == "faBolus will start Exercise once Control-IQ is on. Nothing is sent after your Focus ends.")
        let refusedStop = P.Report(.sleep, on: false, kind: .refused)
        #expect(ControlIQFocusCopy.title(refusedStop) == "Control-IQ Sleep not stopped")
        let overdue = P.Report(.sleep, on: false, kind: .stopOverdue(.notConnected))
        #expect(ControlIQFocusCopy.title(overdue) == "Control-IQ Sleep not stopped yet")
        #expect(
            ControlIQFocusCopy.body(overdue)
                == "Your Focus ended 15 minutes ago, and faBolus hasn't been able to stop Sleep yet. It will once the "
                + "pump connects.")
        #expect(ControlIQFocusCopy.scheduledStopTitle(.exercise) == "Control-IQ Exercise may still be on")
        #expect(
            ControlIQFocusCopy.scheduledStopBody(.sleep)
                == "Your Focus ended 15 minutes ago, and faBolus hadn't stopped Sleep when it last checked. This may "
                + "not be up to date, as faBolus may have been closed. Open faBolus to check whether Sleep stopped.")
        #expect(ControlIQFocusCopy.status(pending: true, startedByFocus: false) == "Waiting to start for your Focus")
        #expect(ControlIQFocusCopy.status(pending: nil, startedByFocus: false) == nil)
        let both = P.Report(.sleep, on: true, kind: .bothAsked)
        #expect(ControlIQFocusCopy.title(both) == "Control-IQ Focus not followed")
    }
}
