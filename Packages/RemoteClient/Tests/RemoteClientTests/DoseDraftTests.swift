import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import RemoteClient

@Suite struct DoseDraftTests {
    private func draft(carbs: Int = 0, _ f: ClientFacts) -> DoseDraft {
        var d = DoseDraft(config: f.config)
        d.setFood(carbs, f)
        return d
    }

    /// Every row of the contract's calculator, answered with the correction, gives the pump's own total rounded
    /// down to its step: the dose the phone works out.
    @Test func everyContractRowGivesThePhonesDose() throws {
        var checked = 0
        for row in try contractRows("bolus_oracle_fixtures.jsonl") {
            let number = { (key: String) in (row[key] as? NSNumber)?.doubleValue }
            guard let ratio = number("cr"), let isf = number("isf"), let target = number("tgt"),
                let iob = number("iob"), let units = number("u")
            else { continue }
            let carbs = number("carbs") ?? 0
            // The wire carries whole grams, milliunits and mg/dL, and only settings the pump can use.
            guard carbs == carbs.rounded(), carbs <= Double(ClientFacts.maxCarbsGrams), iob >= 0, ratio > 0,
                (40...400).contains(target), isf > 0, units <= 25
            else { continue }
            let bg = number("bg").map(Int.init)
            if let bg, !CalculatorGlucose.isValid(mgdl: bg) { continue }
            let f = facts(
                status(
                    mgdl: bg, iob: Int((iob * 1000).rounded()), ratio: Int((ratio * 1000).rounded()), isf: Int(isf),
                    target: Int(target), maxBolus: 1_000_000), config(autoAccept: true))
            let dose = draft(carbs: Int(carbs), f).dose(f)
            #expect(dose == Int((BolusVolume.roundedDown(units) * 1000).rounded()), "\(row)")
            checked += 1
        }
        #expect(checked > 300)
    }

    @Test func itAsksWhetherToCorrectAndHoldsTheAnswerToThatReading() throws {
        let f = facts(status(mgdl: 190))
        var d = draft(carbs: 30, f)
        #expect(!d.isReady(f))
        let question = try #require(d.question(f))
        #expect(question == .correction(above: true, with: 5000, without: 3000))
        expect(d.answer(question, yes: false, f))
        #expect(d.dose(f) == 3000)
        let armed = try #require(d.arm(f))
        #expect(armed.declineCorrection && armed.glucoseMgdl == 190 && armed.correctionMilliunits == nil)
        // Another reading is another question: the answer doesn't carry over.
        let moved = facts(status(mgdl: 195))
        #expect(d.question(moved) != nil && !d.isReady(moved))
        #expect(armed.block(moved, start: nil) == .changed)
        // An answer to a question no longer the one due is dropped.
        expect(!d.answer(question, yes: true, moved))
    }

    @Test func belowTargetItAsksWhetherToReduceAndUnder70ItDoesnt() throws {
        let f = facts(status(mgdl: 90))
        let d = draft(carbs: 30, f)
        #expect(d.question(f) == .correction(above: false, with: 2500, without: 3000))
        let low = facts(status(mgdl: 60))
        let l = draft(carbs: 30, low)
        #expect(l.question(low) == nil)
        #expect(l.dose(low) == 1750, "the reduction always applies")
        #expect(l.message(low)?.contains("low") == true)
    }

    @Test func theSettingThatAcceptsCorrectionsSkipsTheQuestion() {
        let f = facts(status(mgdl: 190), config(autoAccept: true))
        let d = draft(carbs: 30, f)
        #expect(d.question(f) == nil && d.dose(f) == 5000 && d.isReady(f))
        #expect(d.arm(f)?.declineCorrection == false)
    }

    /// An old reading is never used unless the user chose it for this attempt, and never once too old.
    @Test func anOldReadingIsAskedAbout() throws {
        let f = facts(status(mgdl: 190, glucoseAge: 8 * 60))
        var d = draft(carbs: 30, f)
        let question = try #require(d.question(f))
        #expect(question == .staleReading(include: 5000, without: 3000))
        expect(d.answer(question, yes: true, f))
        #expect(d.dose(f) == 5000)
        let armed = try #require(d.arm(f))
        #expect(armed.includeStale && armed.glucoseMgdl == 190)
        // It outlives neither the window it was offered in…
        let later = facts(status(mgdl: 190, glucoseAge: 8 * 60, iobAge: 0), at: 8 * 60)
        #expect(d.dose(later) != 5000)
        // …nor an edit.
        d.setFood(35, f)
        #expect(d.question(f) != nil)
        let old = facts(status(mgdl: 190, glucoseAge: 20 * 60))
        let o = draft(carbs: 30, old)
        #expect(o.question(old) == nil && o.dose(old) == 3000)
        #expect(o.arm(old)?.glucoseMgdl == nil)
    }

    /// Yes to one old reading is no answer about another old one that comes meanwhile.
    @Test func theAnswerAboutAnOldReadingIsForThatReading() throws {
        let f = facts(status(mgdl: 190, glucoseAge: 8 * 60))
        var d = draft(carbs: 30, f)
        let question = try #require(d.question(f))
        expect(d.answer(question, yes: true, f))
        let another = facts(status(mgdl: 250, glucoseAge: 7 * 60))
        #expect(d.question(another) == .staleReading(include: 6500, without: 3000))
        #expect(d.dose(another) == 3000 && !d.isReady(another))
    }

    @Test func aReadingThePumpCautionsAgainstNeverCorrects() {
        let f = facts(status(mgdl: 300, caution: .checkBG))
        let d = draft(carbs: 30, f)
        #expect(d.question(f) == nil && d.dose(f) == 3000)
        #expect(d.arm(f)?.glucoseMgdl == nil)
        #expect(d.message(f)?.contains("check your BG") == true)
    }

    @Test func itGivesNoDoseFromOldPumpValuesOrAnImpossibleReading() {
        let old = facts(status(iobAge: 6 * 60))
        #expect(draft(carbs: 30, old).problem(old) == .waiting)
        #expect(draft(carbs: 30, old).dose(old) == nil)
        let high = facts(status(mgdl: 700))
        #expect(draft(carbs: 30, high).problem(high) == .glucoseTooHigh)
        #expect(!draft(carbs: 30, high).isReady(high))
    }

    /// Carbs turned off on the pump after grams were entered: entered again, never read as units.
    @Test func gramsAreNeverReadAsUnits() {
        let on = facts(status(mgdl: nil))
        var d = draft(carbs: 30, on)
        let off = facts(status(mgdl: nil, ratio: 0, carbsOff: true))
        #expect(d.problem(off) == .enterFoodAgain && !d.isReady(off))
        d.setFood(2000, off)
        #expect(d.dose(off) == 2000)
        #expect(d.arm(off)?.amount == .insulinCalculator(foodMilliunits: 2000, estimateMilliunits: 2000))
    }

    @Test func entriesAreHeldToTheLimitAndThePumpsStep() {
        let f = facts(status(limit: 3000))
        var d = DoseDraft(config: f.config)
        d.setMode(.units)
        d.setUnits(1234, f)
        #expect(d.unitsMilliunits == 1200)
        d.setUnits(9000, f)
        #expect(d.unitsMilliunits == 3000)
        d.setUnits(-5, f)
        #expect(d.unitsMilliunits == 0 && !d.isReady(f))
        let over = draft(carbs: 60, facts(status(mgdl: nil, limit: 3000)))
        #expect(over.isOverLimit(facts(status(mgdl: nil, limit: 3000))))
        #expect(!over.isReady(facts(status(mgdl: nil, limit: 3000))))
    }

    @Test func tiaModeEntersOnlyOddGrams() {
        for (rule, expected) in [(OddCarbsToken.down, [5, 9, 15, 19]), (.up, [5, 11, 15, 21])] {
            let f = facts(status(mgdl: nil), config(odd: rule))
            var d = DoseDraft(config: f.config)
            var seen: [Int] = []
            for _ in 0..<4 {
                d.step(up: true, f)
                seen.append(d.carbsGrams)
            }
            #expect(seen == expected)
            d.setFood(30, f)
            #expect(OddCarbs.accepts(Double(d.carbsGrams)))
        }
    }

    @Test func aReviewedDoseIsNeverSentAsAnother() throws {
        let f = facts(status(mgdl: nil))
        let armed = try #require(draft(carbs: 30, f).arm(f))
        #expect(armed.block(f, start: nil) == nil)
        #expect(armed.block(facts(status(mgdl: nil, iob: 0, ratio: 9000)), start: nil) == .changed)
        #expect(armed.block(facts(status(mgdl: nil, limit: 1000)), start: nil) == .changed)
        #expect(armed.block(facts(status(mgdl: nil), at: 121), start: nil) == .expired)
        #expect(armed.block(f, start: .off) == .start(.off))
    }

    /// Each split a remote may show is the phone's own, from the contract's rows.
    @Test func extendedSplitsMatchTheContract() throws {
        for row in try contractRows("extended_oracle_fixtures.jsonl") {
            guard let total = row["totalMU"] as? Int, let food = row["foodMU"] as? Int,
                let percent = row["nowPercent"] as? Int, let offered = row["offered"] as? Bool
            else { continue }
            let ciqOff = row["ciq"] as? Bool == false
            let f = facts(
                status(offer: .init(longestSeconds: ciqOff ? 28_800 : 7200, stepMilliunits: 50)))
            let dose = ArmedDose(
                draft: DoseDraft(config: nil), armedAt: time(0), milliunits: total, amount: .units(milliunits: total),
                foodShareMilliunits: food, confirmed: [])
            guard offered, let shortest = row["minSec"] as? Int else {
                #expect(dose.split(.init(nowPercent: percent, duration: 900), f) == nil, "\(row)")
                continue
            }
            let split = dose.split(.init(nowPercent: percent, duration: TimeInterval(shortest)), f)
            #expect(split?.nowMilliunits == row["nowMU"] as? Int && split?.laterMilliunits == row["laterMU"] as? Int)
        }
    }

    @Test func theConfirmationIsOneTwoThreeInOrder() {
        var steps = ConfirmSteps()
        expect(!steps.tap(1))
        expect(!steps.tap(2))
        expect(steps.tap(3))
        expect(!steps.tap(3))
        expect(!steps.tap(1))
        expect(!steps.tap(3))
        #expect(steps.done == 0)
        expect(!steps.tap(1))
        expect(!steps.tap(1))
        #expect(steps.done == 1)
        expect(!steps.tap(2))
        expect(steps.tap(3))
    }
}

@Suite struct SentBolusTests {
    private func sent(_ now: ClientTime = time(0)) -> SentBolus {
        SentBolus(
            .init(
                requestId: "m1", sentAt: start, amount: .units(milliunits: 1000), glucoseMgdl: nil,
                includeStaleGlucose: false, noScreenPump: true), milliunits: 1000, now: now)
    }
    private func outcome(_ token: OutcomeToken, id: String = "m1", confirm: [ConfirmationToken] = [])
        -> BolusOutcomePayload
    {
        .init(
            requestId: id, outcome: token, requestedMilliunits: 1000, deliveredMilliunits: nil, message: nil,
            confirm: confirm, sentAt: start)
    }

    @Test func itIsSentAgainOnlyWhileUnansweredFreshAndNotCancelled() {
        var s = sent()
        expect(!s.resendDue(now: time(9)))
        expect(s.resendDue(now: time(10)))
        expect(!s.resendDue(now: time(11)))
        expect(s.resendDue(now: time(120)))
        expect(!s.resendDue(now: time(131)))
        var c = sent()
        c.cancel()
        expect(!c.resendDue(now: time(10)))
        var a = sent()
        expect(a.apply(outcome(.received), now: time(1)))
        expect(!a.resendDue(now: time(20)))
    }

    @Test func outcomesOnlyMoveForwardAndOnlyForThisRequest() {
        var s = sent()
        #expect(!s.apply(outcome(.delivered, id: "other"), now: time(1)) && s.stage == .sending)
        expect(s.apply(outcome(.delivering), now: time(1)))
        expect(!s.apply(outcome(.received), now: time(2)))
        #expect(s.stage == .phone(.delivering))
        expect(s.apply(outcome(.delivered), now: time(3)))
        expect(!s.apply(outcome(.failed), now: time(4)))
        #expect(s.isSettled)
    }

    /// Silence becomes "no answer", never "not delivered", and a late answer still counts.
    @Test func silenceIsNoAnswer() {
        var s = sent()
        expect(!s.waited(now: time(150)))
        expect(s.waited(now: time(151)))
        #expect(s.stage == .noAnswer && s.needsUser && !s.isSettled && s.asks(now: time(200)))
        expect(s.apply(outcome(.delivered), now: time(200)))
        // Partway, a minute with no word about it means the phone lost it.
        var d = sent()
        expect(d.apply(outcome(.accepted), now: time(100)))
        expect(!d.waited(now: time(155)))
        expect(d.waited(now: time(161)))
    }

    /// It comes back after a restart as it was, and one the user cancelled is still never sent again.
    @Test func itSurvivesARestart() throws {
        var s = sent()
        let open = try #require(s.saved)
        let back = try #require(SentBolus(saved: open, now: time(30, uptime: 5)))
        #expect(back.payload == s.payload && back.stage == .sending)
        var resumed = back
        expect(resumed.resendDue(now: time(30, uptime: 5)))
        s.cancel()
        let stopped = try #require(s.saved)
        var cancelled = try #require(SentBolus(saved: stopped, now: time(30, uptime: 5)))
        expect(!cancelled.resendDue(now: time(40, uptime: 15)))
        expect(s.apply(outcome(.stopped), now: time(2)))
        let settled = try #require(s.saved)
        #expect(SentBolus(saved: settled, now: time(30)) == nil, "a settled one isn't kept")
        #expect(SentBolus(saved: Data("junk".utf8), now: time(0)) == nil)
    }
}
