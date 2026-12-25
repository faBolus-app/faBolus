import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import RemoteClient
@testable import WatchContent

/// Entering, confirming and following a bolus: every branch of the Garmin app's flow.
@MainActor
@Suite struct BolusFlowTests {
    @Test func theFirstBolusSaysWhereItIsTurnedOn() {
        let watch = Watch(introSeen: false)
        watch.flow.pressStart()
        #expect(watch.flow.step == .intro)
        watch.flow.continueFromIntro()
        #expect(watch.flow.step == .entry)
        watch.flow.back()
        watch.flow.pressStart()
        #expect(watch.flow.step == .entry, "once")
    }

    /// In range and with nothing to correct, the entry goes straight to the confirm, where a turn sends the dose shown.
    @Test func carbsGoStraightToTheConfirm() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        #expect(!watch.flow.canGoOn, "nothing entered")
        watch.enter(carbs: 30)
        #expect(WatchWords.preview(watch.client.draft!, watch.client.facts) == "3.00 U")
        watch.flow.goOn()
        #expect(watch.flow.step == .confirm && watch.client.armed?.milliunits == 3000)
        watch.confirm()
        #expect(watch.boluses.count == 1)
        #expect(watch.flow.step == nil && !watch.flow.showsRequest && watch.flow.screen == .glance)
        #expect(watch.flow.button.cancel?.label == "Cancel" && watch.flow.button.start == nil)
    }

    /// Less than a whole turn sends nothing: what was turned goes when the Crown rests, and turning back undoes it.
    @Test func onlyAWholeTurnSends() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.pass(1)
        watch.flow.crownRested()
        for turns in [0.4, 0.95, 0.3, -0.5] { watch.flow.turnCrown(turns) }
        #expect(watch.flow.turned == 0.5 && watch.boluses.isEmpty)
        watch.flow.crownRested()
        #expect(watch.flow.turned == 0)
        watch.flow.turnCrown(0.9)
        #expect(watch.boluses.isEmpty, "a new turn, not the rest of the last")
        watch.flow.turnCrown(-1.2)
        #expect(watch.boluses.count == 1 && watch.flow.step == nil, "either way round")
        watch.flow.turnCrown(1)
        #expect(watch.boluses.count == 1)
        #expect(watch.confirms == 1)
    }

    /// The Crown set the amount: what is left of that turn as the dose comes up confirms nothing until it has rested.
    @Test func theTurnThatSetTheAmountDoesntSendIt() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.pass(1)
        for tenth in 1...30 { watch.flow.turnCrown(Double(tenth) / 10) }
        #expect(watch.flow.turned == 0 && watch.boluses.isEmpty && watch.flow.restSeconds > ArmedDose.settleSeconds)
        // Another dose starts over too.
        watch.flow.crownRested()
        watch.flow.back()
        watch.flow.goOn()
        watch.pass(1)
        watch.flow.turnCrown(1)
        #expect(watch.boluses.isEmpty)
    }

    /// Not under an alert or a warning, which take the Crown's screen.
    @Test func nothingIsConfirmedUnderAnAlert() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.pass(1)
        watch.flow.crownRested()
        watch.flow.turnCrown(0.6)
        watch.alerts = [alert("low", .critical)]
        watch.status()
        watch.flow.turnCrown(1)
        #expect(watch.boluses.isEmpty && watch.flow.turned == 0)
    }

    /// With VoiceOver: out of order starts over, and nothing goes on fewer than the three.
    @Test func aWrongTapStartsOver() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        for n in [1, 2, 2, 3, 1, 3, 2, 3, 3] {
            watch.pass(0.4)
            watch.flow.tap(n)
        }
        #expect(watch.boluses.isEmpty && watch.flow.taps == 0)
        watch.confirm()
        #expect(watch.boluses.count == 1)
    }

    /// Above target: both doses, and the answer chosen is the dose sent. Going back from the confirm asks again.
    @Test(arguments: [(true, 5250), (false, 3000)])
    func aCorrectionIsAsked(yes: Bool, dose: Int) throws {
        let watch = Watch()
        watch.mgdl = 200
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        #expect(WatchWords.preview(watch.client.draft!, watch.client.facts) == "5.25 U or 3.00 U")
        #expect(WatchWords.message(watch.client.draft!, watch.client.facts) == "Correction asked next")
        watch.flow.goOn()
        let asked = try #require(watch.flow.asked)
        let answers = WatchWords.answers(asked, watch.client.facts)
        #expect(answers.map(\.label) == ["Corrected", "Carbs only"])
        #expect(answers.map(\.dose) == ["5.25 U", "3.00 U"])
        watch.flow.answer(yes: !yes)
        watch.flow.back()
        #expect(watch.flow.step == .question, "back to change the answer")
        watch.flow.answer(yes: yes)
        #expect(watch.client.armed?.milliunits == dose)
        #expect(
            WatchWords.split(watch.client.armed!, watch.client.facts)
                == (yes ? "3.00 U food + 2.25 U correction" : "3.00 U food · no correction"))
        watch.confirm()
        #expect(watch.boluses.map(\.declineCorrection) == [!yes])
    }

    @Test func belowTargetAReductionIsAsked() throws {
        let watch = Watch()
        watch.mgdl = 80
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        #expect(
            WatchWords.answers(try #require(watch.flow.asked), watch.client.facts).map(\.label) == [
                "Reduced", "Not reduced"
            ])
        watch.flow.answer(yes: false)
        #expect(WatchWords.split(watch.client.armed!, watch.client.facts) == "3.00 U food · not reduced")
    }

    /// The iPhone's setting answers it: nothing is asked and the corrected dose is confirmed.
    @Test func autoAcceptAsksNothing() {
        let watch = Watch()
        watch.mgdl = 200
        watch.autoAccept = true
        watch.config()
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        #expect(watch.flow.step == .confirm && watch.client.armed?.milliunits == 5250)
    }

    @Test(arguments: [true, false]) func anOldReadingIsAskedAbout(include: Bool) throws {
        let watch = Watch()
        watch.mgdl = 200
        watch.glucoseAge = 8 * 60
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        let asked = try #require(watch.flow.asked)
        #expect(WatchWords.answers(asked, watch.client.facts).map(\.label) == ["Include", "Carbs only"])
        watch.flow.answer(yes: include)
        #expect(watch.flow.step == .confirm)
        watch.confirm()
        #expect(watch.boluses.map(\.includeStaleGlucose) == [include])
    }

    /// The doses move while the question shows: a tap aimed at the old ones answers nothing, and the new ones are shown
    /// before they can be chosen.
    @Test func dosesThatMoveAreChosenAgain() {
        let watch = Watch()
        watch.mgdl = 200
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.mgdl = 240
        watch.status()
        #expect(watch.flow.questionChange == .otherDoses)
        watch.flow.answer(yes: true)
        #expect(watch.flow.step == .question && watch.client.armed == nil)
        watch.flow.sawQuestionChange()
        #expect(watch.flow.questionChange == nil)
        watch.flow.answer(yes: true)
        #expect(watch.client.armed?.milliunits == 6250)
    }

    @Test func aQuestionThatGoesReturnsToTheDose() {
        let watch = Watch()
        watch.mgdl = 200
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.mgdl = 110
        watch.status()
        #expect(watch.flow.questionChange == .gone)
        watch.flow.answer(yes: true)
        #expect(watch.client.armed == nil)
        watch.flow.sawQuestionChange()
        #expect(watch.flow.step == .entry && watch.client.draft?.carbsGrams == 30)
    }

    /// The half over the limit can't be chosen; the other can.
    @Test func aDoseOverTheLimitCantBeChosen() {
        let watch = Watch()
        watch.mgdl = 200
        watch.maxBolus = 4000
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.flow.answer(yes: true)
        #expect(watch.flow.step == .question)
        watch.flow.answer(yes: false)
        #expect(watch.flow.step == .confirm)
        watch.flow.back()
        watch.flow.back()
        watch.enter(carbs: 30)
        #expect(
            !watch.flow.canGoOn
                && WatchWords.preview(watch.client.draft!, watch.client.facts) == "Over the 4.00 U limit")
    }

    /// What the dose was confirmed against moves: it says so, forgets the taps, and sends nothing.
    @Test func aDoseThatChangedIsntSent() {
        let watch = Watch()
        watch.mgdl = 200
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.flow.answer(yes: true)
        watch.pass(1)
        watch.flow.tap(1)
        watch.flow.tap(2)
        watch.mgdl = 160
        watch.status()
        #expect(watch.client.armBlock.map { WatchWords.block($0) } == "Dose changed")
        watch.flow.tap(3)
        watch.confirm()
        #expect(watch.boluses.isEmpty && watch.flow.step == .confirm)
        watch.flow.back()
        #expect(watch.flow.step == .question)
    }

    /// Turned off on the iPhone, or the phone gone quiet, while the dose waits: nothing goes.
    @Test func aBlockedDoseIsntSent() {
        for quiet in [true, false] {
            let watch = Watch()
            watch.mgdl = 110
            watch.status()
            watch.flow.pressStart()
            watch.enter(carbs: 30)
            watch.flow.goOn()
            if quiet {
                watch.pass(65, quiet: true)
            } else {
                watch.enabled = false
                watch.config()
            }
            for n in 1...3 { watch.flow.tap(n) }
            #expect(watch.boluses.isEmpty)
        }
    }

    /// A glance away keeps what was entered; a longer one drops it, confirmed or not.
    @Test func aLongLookAwayDropsTheBolus() {
        let watch = Watch()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.looking(false)
        watch.sleep(60)
        watch.flow.looking(true)
        #expect(watch.flow.step == .entry && watch.client.draft?.carbsGrams == 30)
        watch.flow.looking(false)
        watch.sleep(121)
        watch.flow.looking(true)
        #expect(watch.flow.step == nil && watch.client.draft == nil && watch.boluses.isEmpty)
    }

    /// Lost connection just before the last tap: nothing goes, and it says why.
    @Test func withNoConnectionNothingGoes() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 30)
        watch.flow.goOn()
        watch.phone.connected = false
        watch.confirm()
        #expect(watch.boluses.isEmpty && watch.client.sent == nil)
        #expect(watch.client.armBlock.map { WatchWords.block($0) } == "iPhone not connected")
    }

    // MARK: Extended

    /// Half now over two hours to start with, stepped only through what fits; the confirm then shows the split and the
    /// taps start again.
    @Test func anExtendedBolus() throws {
        let watch = Watch()
        watch.mgdl = 110
        watch.noPumpScreen = true
        watch.offer = ExtendedBolusOffer(longestSeconds: 7200, stepMilliunits: 10)
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 40)
        watch.flow.goOn()
        watch.pass(1)
        watch.flow.tap(1)
        watch.flow.openExtend()
        #expect(watch.flow.step == .extend && watch.flow.taps == 0)
        var choice = try #require(watch.flow.extendStart)
        #expect(choice.nowPercent == 50 && choice.duration == 7200)
        #expect(watch.flow.extendStep(choice, share: false, up: true) == choice, "the longest there is")
        choice = watch.flow.extendStep(choice, share: false, up: false)
        #expect(choice.duration == 7200 - ExtendedBolus.durationStep)
        choice = watch.flow.extendStep(choice, share: true, up: true)
        #expect(choice.nowPercent == 50 + ExtendedBolus.nowPercentStep)
        watch.flow.extend(choice)
        #expect(watch.flow.step == .confirm)
        #expect(WatchWords.split(watch.client.armed!, watch.client.facts)?.contains(" over ") == true)
        watch.confirm()
        #expect(watch.boluses.first?.extended?.nowPercent == choice.nowPercent)
    }

    @Test func anExtendedBolusCanGoBackToAllNow() throws {
        let watch = Watch()
        watch.mgdl = 110
        watch.offer = ExtendedBolusOffer(longestSeconds: 7200, stepMilliunits: 10)
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 40)
        watch.flow.goOn()
        watch.flow.openExtend()
        let half: ExtendedBolus.Choice = try #require(watch.flow.extendStart)
        watch.flow.extend(half)
        watch.flow.extend(nil)
        watch.confirm()
        #expect(watch.boluses.count == 1 && watch.boluses[0].extended == nil)
    }

    @Test func onAPumpThatTakesNoneItIsntOffered() {
        let watch = Watch()
        watch.mgdl = 110
        watch.status()
        watch.flow.pressStart()
        watch.enter(carbs: 40)
        watch.flow.goOn()
        watch.flow.openExtend()
        #expect(watch.flow.extendChoices.isEmpty && watch.flow.step == .confirm)
    }

    // MARK: The request

    /// It ends in something to read: its screen comes back once, with a buzz, and not for one the user cancelled.
    @Test(arguments: [OutcomeToken.failed, .refused, .unknown])
    func aRequestThatNeedsTheUserComesBack(_ outcome: OutcomeToken) {
        let watch = Watch()
        watch.send()
        #expect(watch.buzzes.isEmpty)
        watch.outcome(outcome, message: "Why")
        #expect(watch.flow.showsRequest && watch.buzzes == [.warning])
        watch.flow.closeRequest()
        watch.pass(3)
        #expect(!watch.flow.showsRequest && watch.buzzes.count == 1)
    }

    @Test func oneTheUserCancelledDoesnt() {
        let watch = Watch()
        watch.send()
        watch.flow.pressCancel()
        watch.outcome(.refused, message: "Cancelled")
        #expect(!watch.flow.showsRequest && watch.buzzes.isEmpty)
    }

    @Test func noAnswerForTooLongSaysSo() {
        let watch = Watch()
        watch.send()
        watch.pass(155)
        #expect(watch.client.sent?.stage == .noAnswer && watch.flow.showsRequest)
    }

    /// The phone asks about something: going on shows the same dose to confirm, and only the taps send it.
    @Test func thePhonesQuestionIsConfirmedAgain() {
        let watch = Watch()
        watch.send()
        watch.outcome(.failed, message: "Low insulin", confirm: [.lowInsulin])
        #expect(watch.flow.offersGoOn)
        watch.flow.confirmAgain()
        #expect(watch.flow.step == .confirm && watch.boluses.count == 1 && !watch.flow.showsRequest)
        watch.confirm()
        #expect(watch.boluses.count == 2 && watch.boluses[1].confirmed == [.lowInsulin])
        #expect(Set(watch.boluses.map(\.requestId)).count == 2)
    }

    @Test func thePhonesQuestionRunsOut() {
        let watch = Watch()
        watch.send()
        watch.outcome(.failed, message: "Low insulin", confirm: [.lowInsulin])
        watch.pass(121)
        #expect(!watch.flow.offersGoOn)
        watch.flow.confirmAgain()
        #expect(watch.flow.step == nil && watch.boluses.count == 1)
    }

    // MARK: The button

    @Test func theButtonSaysWhyNot() {
        let watch = Watch()
        #expect(watch.flow.button == BolusButton(start: .bolus))
        watch.block = .cartridgeNotReady
        watch.status()
        #expect(watch.flow.button.start == .blocked("Cartridge not ready"))
        watch.flow.pressStart()
        #expect(watch.flow.step == nil)
        watch.block = .readOnly
        watch.status()
        #expect(watch.flow.button.start == .readOnly)
        watch.block = nil
        watch.basal = .suspended
        watch.status()
        #expect(watch.flow.button.start == .suspended("Suspended"))
        watch.flow.pressStart()
        #expect(watch.flow.step == .entry, "not a dead end: the entry says it again")
    }

    /// Asked of a phone that has gone quiet: it says so until the phone answers, or it couldn't be asked.
    @Test func aBlockedPressAsksThePhone() {
        let watch = Watch()
        watch.pass(65, quiet: true)
        #expect(watch.flow.button.start == .blocked("No reply from faBolus"))
        watch.flow.pressStart()
        #expect(watch.flow.button.start == .asking("Checking iPhone"))
        watch.pass(13, quiet: true)
        #expect(watch.flow.button.start == .blocked("No reply from faBolus"))
        watch.flow.pressStart()
        watch.status()
        #expect(watch.flow.button.start == .bolus)
        watch.phone.connected = false
        watch.flow.pressStart()
        #expect(watch.flow.button.start == .asking("Not sent. Try again"))
        watch.pass(4, quiet: true)
        #expect(watch.flow.button.start == .blocked("iPhone not connected"))
    }

    // MARK: Cancel

    @Test func cancelSaysWhatBecameOfIt() {
        let watch = Watch()
        watch.send()
        watch.outcome(.delivering)
        watch.flow.pressCancel()
        #expect(watch.cancels == 1 && watch.flow.button.cancel?.label == "Cancelling" && watch.flow.banner.shown == nil)
        watch.pass(6)
        #expect(watch.flow.button.cancel?.hint == "Not stopped yet. Use the pump")
        watch.flow.pressCancel()
        #expect(watch.cancels == 2, "never refused")
        watch.phone.connected = false
        watch.flow.pressCancel()
        #expect(watch.flow.banner.shown?.text == "Cancel not sent. Stop it on the pump")
        #expect(watch.flow.banner.shown?.isWarning == true)
        watch.pass(10, quiet: true)
        #expect(watch.flow.banner.shown != nil, "a warning stays until it's closed")
        watch.flow.closeBanner()
        #expect(watch.flow.banner.shown == nil)
    }

    /// Handed over and then lost: it's said, not left as "Cancelling".
    @Test func aLostCancelWarns() {
        let watch = Watch()
        watch.send()
        watch.outcome(.delivering)
        watch.phone.loses = true
        watch.flow.pressCancel()
        watch.pass(1)
        #expect(watch.flow.banner.shown?.isWarning == true)
        #expect(watch.flow.button.cancel?.label == "Cancel")
    }

    @Test func aBolusFromElsewhereCanBeCancelled() {
        let watch = Watch()
        watch.active = ActiveBolus(requestedMilliunits: 2000, deliveredMilliunits: nil, startedAt: watch.now)
        watch.block = .bolusInProgress
        watch.status()
        #expect(watch.flow.button == BolusButton(cancel: .init(label: "Cancel")))
        watch.flow.pressCancel()
        #expect(watch.flow.banner.shown?.text == "Cancel sent" && watch.cancels == 1)
        watch.pass(4)
        #expect(watch.flow.banner.shown == nil, "a note goes by itself")
    }

    /// The status is old and the phone quiet: Cancel is still there, says that, and warns that it may not arrive.
    @Test func cancelOnAnOldStatus() {
        let watch = Watch()
        watch.active = ActiveBolus(requestedMilliunits: 2000, deliveredMilliunits: nil, startedAt: watch.now)
        watch.status()
        watch.pass(65, quiet: true)
        #expect(watch.flow.button.cancel?.hint == "Cancel · bolus status old")
        watch.flow.pressCancel()
        #expect(watch.flow.banner.shown?.isWarning == true && watch.cancels == 1)
    }

    /// The wrist is down, so nothing ticks: the refusal is felt as it comes.
    @Test func aRefusalIsFeltWithoutATick() {
        let watch = Watch()
        watch.send()
        watch.flow.looking(false)
        watch.phone.say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: watch.client.sent?.id ?? "", outcome: .refused, requestedMilliunits: nil,
                    deliveredMilliunits: nil, message: nil, confirm: [], sentAt: watch.now)))
        #expect(watch.buzzes == [.warning] && watch.flow.showsRequest)
        watch.flow.looking(true)
        #expect(watch.buzzes.count == 1)
    }

    /// Settings left before the newest ones came, and found late, change nothing; newer ones left since do.
    @Test func lateSettingsDontUndoNewerOnes() throws {
        let watch = Watch()
        let old = try #require(watch.client.config)
        watch.screens = [.glucose, .details]
        watch.sleep(5)
        watch.config()
        watch.status()
        let newer = try #require(watch.client.config)
        watch.sleep(600)
        func left(_ config: WatchConfig, at sentAt: Int) {
            watch.phone.leave(.config(config))
            watch.phone.leave(
                .status(
                    StatusPayload(
                        sentAt: sentAt, configRevision: config.revision, pumpLink: .connected, bolusBlock: nil)))
        }
        left(old, at: start + 1)
        #expect(watch.client.config == newer)
        left(old, at: watch.now)
        #expect(watch.client.config == old && watch.client.status?.isKept == true)
    }

    // MARK: The review

    @Test func anUnknownOutcomeIsReviewedAndCleared() throws {
        let watch = Watch()
        watch.noPumpScreen = true
        watch.block = .outcomeUnknown
        watch.reviewable = true
        watch.status()
        #expect(watch.flow.button.isSplit && watch.flow.button.start == .review)
        watch.flow.pressStart()
        #expect(watch.flow.reviewButton == nil && WatchWords.review(.reading) == "Reading the pump")
        guard case .reviewUnknown(let ask)? = watch.phone.sent.last(where: { $0.kind == .reviewUnknown }) else {
            Issue.record("nothing was asked")
            return
        }
        let review = UnknownReviewPayload.Review(
            readAt: watch.now, outcomes: [.init(requestedMilliunits: 3000, at: watch.now - 300)], lastBolus: nil,
            insulinOnBoardMilliunits: 500)
        watch.phone.say(
            .unknownReview(UnknownReviewPayload(requestId: ask.requestId, answer: .review(review), sentAt: watch.now)))
        #expect(watch.flow.reviewButton == .clear)
        watch.pass(125)
        #expect(watch.flow.reviewButton == .readAgain, "too old to clear by")
        watch.flow.closeReview()
        #expect(watch.client.review == nil)
    }
}
