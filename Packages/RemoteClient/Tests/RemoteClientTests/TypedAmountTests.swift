import MacContent
import RemoteContent
import RemoteProtocol
import Testing

@testable import RemoteClient

/// The amount typed on the bolus screen: what is on screen is what counts, or it can't be confirmed.
@Suite struct TypedAmountTests {
    private func draft(_ mode: DoseDraft.Mode, _ f: ClientFacts) -> DoseDraft {
        var draft = DoseDraft(config: f.config)
        draft.setMode(mode)
        return draft
    }

    @Test func gramsAreWholeAndWithinTheLimit() {
        let f = facts(status(mgdl: nil))
        var d = draft(.carbs, f)
        for (text, grams, agrees) in [
            ("45", 45, true), ("", 0, true), (" 30 ", 30, true), ("300", 200, false), ("1.5", 1, false),
            ("1.9", 1, false), ("abc", 0, false), ("-20", 0, false), ("1,000", 1, true), ("1234", 0, false)
        ] {
            d.take(text, f)
            #expect(d.carbsGrams == grams, "\(text)")
            expect(d.agrees(text, f) == agrees, "\(text)")
            expect((d.typedNote(text, f) == nil) == agrees, "\(text)")
        }
    }

    @Test func unitsTakeACommaOrAPointAndThePumpsStep() {
        let f = facts(status(limit: 3000))
        var d = draft(.units, f)
        for (text, milliunits, agrees) in [
            ("1.5", 1500, true), ("1,5", 1500, true), ("1.", 1000, true), (".25", 250, true), ("1.53", 1500, false),
            ("9", 3000, false), ("1.2.3", 0, false), ("+1", 0, false), ("1e2", 0, false)
        ] {
            d.take(text, f)
            #expect(d.unitsMilliunits == milliunits, "\(text)")
            expect(d.agrees(text, f) == agrees, "\(text)")
        }
        d.take("2.05", f)
        #expect(d.typedText(f) == "2.05")
    }

    /// Tia mode counts an odd amount; the even one typed is never confirmed as it stands.
    @Test func anEvenAmountIsPointedOutInTiaMode() {
        let f = facts(status(mgdl: nil), config(odd: .down))
        var d = draft(.carbs, f)
        d.take("46", f)
        #expect(d.carbsGrams == 45)
        #expect(d.typedNote("46", f) == "This counts as 45 g. Press Return to use it.")
        #expect(d.typedText(f) == "45")
    }

    /// Showing the amount again as it is keeps the answer given for it.
    @Test func theSameAmountKeepsItsAnswer() throws {
        let f = facts(status(mgdl: 190))
        var d = draft(.carbs, f)
        d.take("30", f)
        let question = try #require(d.question(f))
        let answered = d.answer(question, yes: true, f)
        #expect(answered)
        d.take("30", f)
        #expect(d.question(f) == nil)
        d.take("31", f)
        #expect(d.question(f) != nil)
    }

    /// Going back from the dose an answer led to asks again, with the amount as it was.
    @Test func goingBackAsksAgain() throws {
        let f = facts(status(mgdl: 190))
        var d = draft(.carbs, f)
        d.take("30", f)
        let question = try #require(d.question(f))
        #expect(BolusWords.title(question) == "Add a correction?")
        #expect(BolusWords.why(question, f) == "above target 110 mg/dL")
        let answered = d.answer(question, yes: true, f)
        #expect(answered && d.isReady(f))
        d.askAgain()
        #expect(d.question(f) == question && d.carbsGrams == 30)
    }

    /// Grams typed before carbs were turned off on the pump don't become units of food.
    @Test func gramsTypedDontBecomeUnits() {
        let on = facts(status(mgdl: nil))
        var d = draft(.carbs, on)
        d.take("30", on)
        let off = facts(status(mgdl: nil, ratio: 0, carbsOff: true))
        #expect(d.typedText(off).isEmpty)
        d.take("", off)
        #expect(!d.isReady(off))
    }

    @Test func theConfirmationNamesWhatIsInTheDose() throws {
        let f = facts(status(mgdl: 190))
        var d = draft(.carbs, f)
        d.take("30", f)
        let question = try #require(d.question(f))
        let answered = d.answer(question, yes: false, f)
        #expect(answered)
        #expect(BolusWords.parts(try #require(d.arm(f))) == ["30 g carbs", "No correction"])
        d.take("31", f)
        let next = try #require(d.question(f))
        let yes = d.answer(next, yes: true, f)
        #expect(yes)
        #expect(BolusWords.parts(try #require(d.arm(f))) == ["31 g carbs", "2.00 U correction", "From 190 mg/dL"])
    }
}
