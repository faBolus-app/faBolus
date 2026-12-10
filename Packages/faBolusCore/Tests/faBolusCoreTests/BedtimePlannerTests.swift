import Foundation
import Testing

@testable import faBolusCore

/// When the bedtime check runs: each trigger, at most one warning a night, the time trigger's fallback,
/// and what survives a relaunch.
@Suite struct BedtimePlannerTests {
    typealias T = BedtimeCheckTests
    let wording = BedtimeWording(calendar: T.calendar)
    let issue = BedtimeIssue.batteryLow(percent: 20, alertPercent: 25)

    /// Runs the planner, counting the checks a trigger ran and answering with `issues`.
    struct Run {
        var planner = BedtimePlanner()
        var settings: BedtimeCheckSettings
        var issues: [BedtimeIssue]
        var checks = 0
        let wording: BedtimeWording

        mutating func handle(_ event: BedtimePlanner.Event, at now: Date) {
            let issues = issues
            var count = 0
            planner.handle(event, settings: settings, now: now, wording: wording) { wake, purpose in
                if purpose == .trigger { count += 1 }
                return BedtimeReport(issues: issues, wake: wake)
            }
            checks += count
        }
        var notice: BedtimeNotice? { planner.notice }
    }

    func run(_ triggers: Set<BedtimeCheckSettings.Trigger>, issues: [BedtimeIssue]? = nil, allClear: Bool = false)
        -> Run
    {
        Run(
            settings: BedtimeCheckSettings(triggers: triggers, sendsAllClear: allClear), issues: issues ?? [issue],
            wording: wording)
    }

    // MARK: The time trigger

    @Test func theTimeTriggerChecksAtBedtimeAndWarnsOnce() {
        var r = run([.time])
        r.handle(.tick, at: T.at(10, 22, 3))
        #expect(r.notice?.kind == .report && r.notice?.fireDate == nil && r.notice?.until == T.at(11, 7))
        #expect(r.notice?.title == "Before bed: charge the pump")
        #expect(r.notice.map { $0.watchBody != nil && $0.watchBody != $0.body } == true)
        let first = r.notice
        r.handle(.tick, at: T.at(10, 22, 5))
        r.handle(.tick, at: T.at(10, 23))
        #expect(r.notice == first && r.checks == 1)
    }

    @Test func theTimeTriggerHoldsAFallbackThatFiresIfNoCheckRuns() {
        var r = run([.time])
        r.handle(.tick, at: T.at(10, 18))
        #expect(r.checks == 0)
        #expect(r.notice?.kind == .couldNotCheck && r.notice?.fireDate == T.at(10, 22, 15))
        #expect(r.notice?.until == T.at(11, 7))
        // faBolus didn't run until after the window: the fallback was shown, and that is the night's warning.
        r.handle(.tick, at: T.at(10, 22, 40))
        #expect(r.checks == 0 && r.notice?.kind == .couldNotCheck)
        r.handle(.focus(true), at: T.at(10, 23))
        #expect(r.checks == 0)
    }

    @Test func aCheckWithNothingToReportWithdrawsTheFallbackAndSendsNothing() {
        var r = run([.time], issues: [])
        r.handle(.tick, at: T.at(10, 18))
        #expect(r.notice?.kind == .couldNotCheck)
        r.handle(.tick, at: T.at(10, 22, 1))
        #expect(r.notice == nil && r.checks == 1)
        // Checked for tonight: no second check in the window, and no fallback held again.
        r.handle(.tick, at: T.at(10, 22, 10))
        #expect(r.notice == nil && r.checks == 1)
        // The next day holds the next night's fallback.
        r.handle(.tick, at: T.at(11, 8))
        #expect(r.notice?.kind == .couldNotCheck && r.notice?.fireDate == T.at(11, 22, 15))
    }

    @Test func allClearIsSentOnlyWhenAskedFor() {
        var r = run([.time], issues: [], allClear: true)
        r.handle(.tick, at: T.at(10, 22, 1))
        #expect(r.notice?.kind == .allClear && r.notice?.title == BedtimeWording.allClearTitle)
    }

    @Test func turningTheTimeTriggerOffWithdrawsAPendingFallback() {
        var r = run([.time])
        r.handle(.tick, at: T.at(10, 18))
        #expect(r.notice != nil)
        r.settings.triggers = [.focus]
        r.handle(.tick, at: T.at(10, 18, 1))
        #expect(r.notice == nil)
    }

    // MARK: Focus

    @Test func aFocusTurningOnChecksOnItsEdge() {
        var r = run([.focus])
        r.handle(.focus(true), at: T.at(10, 21, 30))
        #expect(r.notice?.kind == .report && r.checks == 1)
        // The same value again is no edge.
        r.handle(.focus(true), at: T.at(10, 21, 35))
        #expect(r.checks == 1)
    }

    @Test func aFocusInTheAfternoonIsNotBedtime() {
        var r = run([.focus])
        r.handle(.focus(true), at: T.at(10, 15))
        #expect(r.notice == nil && r.checks == 0)
    }

    @Test func aTriggerTheUserLeftOffDoesNothing() {
        var r = run([.time])
        r.handle(.focus(true), at: T.at(11, 1))
        #expect(r.checks == 0)
    }

    // MARK: Control-IQ Sleep

    @Test func controlIQSleepStartingChecks() {
        var r = run([.controlIQSleep])
        r.handle(.controlIQ(.normal, at: T.at(10, 21, 50)), at: T.at(10, 21, 50))
        r.handle(.controlIQ(.sleep, at: T.at(10, 22)), at: T.at(10, 22))
        #expect(r.notice?.kind == .report && r.checks == 1)
        r.handle(.controlIQ(.sleep, at: T.at(10, 22, 10)), at: T.at(10, 22, 10))
        #expect(r.checks == 1)
    }

    /// Sleep found on with nothing recent before it (a relaunch at 3 am) can't say when it began: no check.
    @Test func sleepFoundWithoutItsStartDoesNothing() {
        var r = run([.controlIQSleep])
        r.handle(.controlIQ(.sleep, at: T.at(11, 3)), at: T.at(11, 3))
        #expect(r.checks == 0)
        var late = run([.controlIQSleep])
        late.handle(.controlIQ(.normal, at: T.at(10, 20)), at: T.at(10, 20))
        late.handle(.controlIQ(.sleep, at: T.at(11, 2)), at: T.at(11, 2))
        #expect(late.checks == 0)
    }

    @Test func anOlderReadingDoesNotMoveTheActivityBack() {
        var r = run([.controlIQSleep])
        r.handle(.controlIQ(.sleep, at: T.at(10, 22)), at: T.at(10, 22))
        r.handle(.controlIQ(.normal, at: T.at(10, 21)), at: T.at(10, 22, 1))
        r.handle(.controlIQ(.sleep, at: T.at(10, 22, 5)), at: T.at(10, 22, 5))
        #expect(r.checks == 0)
    }

    // MARK: Once a night

    @Test func severalTriggersWarnOnceANight() {
        var r = run([.time, .focus, .controlIQSleep])
        r.handle(.focus(true), at: T.at(10, 21, 30))
        let first = r.notice
        #expect(first?.kind == .report)
        r.handle(.controlIQ(.normal, at: T.at(10, 21, 55)), at: T.at(10, 21, 55))
        r.handle(.controlIQ(.sleep, at: T.at(10, 22)), at: T.at(10, 22))
        r.handle(.tick, at: T.at(10, 22, 2))
        #expect(r.notice == first && r.checks == 1)
        // Gone in the morning (the next night's fallback is held in its place), and the next night warns again.
        r.handle(.focus(false), at: T.at(11, 7))
        #expect(r.notice?.kind == .couldNotCheck && r.notice?.until == T.at(12, 7))
        r.handle(.focus(true), at: T.at(11, 21, 30))
        #expect(r.notice?.kind == .report && r.notice?.until == T.at(12, 7))
    }

    @Test func anEarlierEmptyCheckLetsALaterTriggerCheckAgain() {
        var r = run([.focus, .controlIQSleep], issues: [])
        r.handle(.focus(true), at: T.at(10, 21))
        #expect(r.notice == nil && r.checks == 1)
        r.issues = [issue]
        r.handle(.controlIQ(.normal, at: T.at(10, 21, 55)), at: T.at(10, 21, 55))
        r.handle(.controlIQ(.sleep, at: T.at(10, 22)), at: T.at(10, 22))
        #expect(r.notice?.kind == .report && r.checks == 2)
    }

    /// A shown notice is never reworded; it goes once a fresh check finds nothing left, and nothing more
    /// comes that night.
    @Test func aShownReportGoesWhenItIsDealtWith() {
        var r = run([.focus, .time])
        r.handle(.focus(true), at: T.at(10, 21, 30))
        let shown = r.notice
        r.issues = [.batteryLow(percent: 19, alertPercent: 25)]
        r.handle(.tick, at: T.at(10, 21, 40))
        #expect(r.notice == shown)
        r.issues = []
        r.handle(.tick, at: T.at(10, 21, 50))
        #expect(r.notice == nil)
        r.issues = [issue]
        r.handle(.tick, at: T.at(10, 22, 1))
        #expect(r.notice == nil)
    }

    @Test func turningEveryTriggerOffWithdrawsTheNotice() {
        var r = run([.focus])
        r.handle(.focus(true), at: T.at(10, 21, 30))
        r.settings.triggers = []
        r.handle(.tick, at: T.at(10, 21, 31))
        #expect(r.notice == nil)
    }

    @Test func aRelaunchKeepsTheNightsWarningAndTheEdges() throws {
        var r = run([.focus, .controlIQSleep])
        r.handle(.controlIQ(.normal, at: T.at(10, 21, 55)), at: T.at(10, 21, 55))
        r.handle(.focus(true), at: T.at(10, 21, 56))
        let saved = try JSONEncoder().encode(r.planner)
        var relaunched = run([.focus, .controlIQSleep])
        relaunched.planner = try JSONDecoder().decode(BedtimePlanner.self, from: saved)
        #expect(relaunched.notice == r.notice)
        relaunched.handle(.focus(true), at: T.at(10, 22))
        relaunched.handle(.controlIQ(.sleep, at: T.at(10, 22)), at: T.at(10, 22))
        #expect(relaunched.checks == 0 && relaunched.notice == r.notice)
    }

    // MARK: Nights

    @Test func theNightIsTheOneUnderWayOrTheNext() {
        let s = BedtimeCheckSettings(triggers: [.time])
        #expect(
            BedtimePlanner.night(at: T.at(11, 3), settings: s, calendar: T.calendar)
                == .init(bedtime: T.at(10, 22), wake: T.at(11, 7)))
        #expect(
            BedtimePlanner.night(at: T.at(11, 8), settings: s, calendar: T.calendar)
                == .init(bedtime: T.at(11, 22), wake: T.at(12, 7)))
        // A bedtime after midnight.
        let late = BedtimeCheckSettings(triggers: [.time], bedtimeMinutes: 60, wakeMinutes: 9 * 60)
        #expect(
            BedtimePlanner.night(at: T.at(10, 23), settings: late, calendar: T.calendar)
                == .init(bedtime: T.at(11, 1), wake: T.at(11, 9)))
    }

    @Test func aTimeTriggerForANightLongerThanTheLongestIsIgnored() {
        var r = run([.time])
        r.settings.bedtimeMinutes = 12 * 60
        r.handle(.tick, at: T.at(10, 12, 1))
        #expect(r.notice == nil && r.checks == 0)
    }
}

/// A saved planner a later build wrote, or one partly damaged, keeps what it can read.
@Suite struct BedtimePlannerCodingTests {
    @Test func aSavedPlannerKeepsWhatItCanRead() throws {
        let json = #"{"warnedUntil":800000000,"activity":"x","focusOn":true,"later":1}"#
        let p = try JSONDecoder().decode(BedtimePlanner.self, from: Data(json.utf8))
        #expect(p.warnedUntil == Date(timeIntervalSinceReferenceDate: 800_000_000))
        #expect(p.activity == nil && p.focusOn)
    }
}
