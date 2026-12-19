import Alerts
import Foundation
import PumpScript
import PumpSession
import TandemLink
import TandemMessages
import Testing
import StatusContent
import faBolusCore

@testable import PhoneApp

/// The Live Activity's bolus and alert screens, against the scripted pump: every dose through the remote
/// composer and the phone's delivery path, the watch's 1 → 2 → 3 confirm, and taps from a screen that
/// isn't the current one doing nothing.
@MainActor
@Suite struct LiveActivityFlowTests {
    @MainActor struct Rig {
        let phone: Phone
        let model: AppModel
        let activity: RecordingLiveActivity

        var flow: LiveActivityFlow { model.liveActivityFlow }
        var panel: LiveActivityPanel { flow.panel }
        var view: LiveActivityPanel.Screen { panel.view }
        var pump: ScriptedPump { phone.mock.pump }

        /// A tap on the screen showing now, as the Live Activity sends it.
        func tap(_ action: LiveActivityAction, unlocked: Bool = true) async {
            await deliver(drawnTap(action), unlocked: unlocked)
        }

        func tap(_ action: LiveActivityAction, on screen: String, unlocked: Bool = true) async {
            await deliver(
                LiveActivityTap(screen: screen, action: action, drawn: drawnTap(action).drawn), unlocked: unlocked)
        }

        /// The tap a button on the picture showing now sends, with what it was drawn on.
        func drawnTap(_ action: LiveActivityAction) -> LiveActivityTap {
            var drawn: String?
            if action == .cycleSpan {
                drawn = String(model.settings.liveActivityLayout.plotRangeHours)
            } else if case .entry(let e) = view {
                drawn = e.position
            } else if action == .cancelBolus, case .result(let r) = view {
                drawn = r.request
            }
            return LiveActivityTap(screen: panel.screen, action: action, drawn: drawn)
        }

        func deliver(_ tap: LiveActivityTap, unlocked: Bool = true) async {
            let model = model
            await phone.driving(model) { await model.liveActivityTapped(tap, unlocked: unlocked) }
        }

        /// One tap that iOS delivers twice, as it runs a tap relayed from a Mac: one run after the other, or
        /// (`together`) the second while the first is still going.
        func tapDeliveredTwice(_ action: LiveActivityAction, together: Bool = false, unlocked: Bool = true) async {
            let tap = drawnTap(action)
            guard together else {
                await deliver(tap, unlocked: unlocked)
                await deliver(tap, unlocked: unlocked)
                return
            }
            let model = model
            await phone.driving(model) {
                async let first: Void = model.liveActivityTapped(tap, unlocked: unlocked)
                async let second: Void = model.liveActivityTapped(tap, unlocked: unlocked)
                _ = await (first, second)
            }
        }

        func entries() async -> [RemoteBolusLedger.Entry] {
            await model.ledger.ledger.allEntries.filter { $0.request.ledgerKey.peerId == LiveActivityFlow.peerId }
        }

        var initiates: Int { pump.arrivals(of: InitiateBolusRequest.self).count }

        /// Waits, with the pump's clock moving, until the result's headline is `headline`.
        func result(_ headline: String) async -> Bool {
            await phone.until(model) {
                if case .result(let r) = view { return r.headline == headline }
                return false
            }
        }

        /// Entry in units at `units`, from the card.
        func units(_ milliunits: Int) async {
            await tap(.startBolus)
            if case .entry(let e) = view, e.mode != .units { await tap(.switchMode) }
            for _ in 0..<(milliunits / 1000) { await tap(.adjust(up: true, coarse: true)) }
            for _ in 0..<((milliunits % 1000) / 50) { await tap(.adjust(up: true, coarse: false)) }
        }

        func confirm() async {
            for n in 1...3 { await tap(.tap(n)) }
        }
    }

    func rig(
        bolusing: Bool = true, mobi: Bool = false, _ configure: (ScriptedPump) -> Void = { _ in }
    ) async -> Rig {
        let phone = mobi ? Phone(profile: .mobi()) : Phone()
        if mobi { phone.mock.deliversToMobi = true }
        configure(phone.mock.pump)
        let activity = RecordingLiveActivity()
        let model = await phone.launch(liveActivity: activity)
        _ = await phone.until(model) { model.pump.link == .connected }
        // The link has held (a Mobi's hold is 20 s), so the delivery's untested commands may go out.
        await phone.run(model, for: mobi ? 25 : 12)
        model.settings.liveActivityEnabled = true
        model.settings.liveActivityBolusEnabled = bolusing
        await phone.settle(model)
        return Rig(phone: phone, model: model, activity: activity)
    }

    /// The amount chosen with − and +, the review, then 1, 2, 3 in order: delivered once, through the
    /// ledger as the Live Activity's own request, and the Live Activity was told at each step.
    @Test func aUnitsDoseIsDeliveredAfterOneTwoThree() async {
        let r = await rig()
        #expect(r.view == .idle(.bolus))
        await r.units(1000)
        await r.tap(.adjust(up: false, coarse: false))
        guard case .entry(let entry) = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        #expect(entry.value == "0.95 U")
        #expect(entry.canReview)
        await r.tap(.review)
        guard case .review(let review) = r.view else {
            Issue.record("expected the review, got \(r.view)")
            return
        }
        #expect(review.units == "0.95 U" && review.taps == 0)
        await r.tap(.tap(1))
        await r.tap(.tap(2))
        #expect(r.initiates == 0, "nothing goes before the third tap")
        if case .review(let counted) = r.view { #expect(counted.taps == 2) }
        await r.tap(.tap(3))
        #expect(await r.result("Delivered"))
        let entries = await r.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.request.totalUnits == 0.95)
        #expect(r.initiates == 1)
        #expect(r.activity.shown.last?.content.panel == r.panel)
        await r.tap(.close)
        #expect(r.view == .idle(.bolus))
        await r.model.shutdown()
    }

    /// A tap out of order starts the count again; a tap from an older screen, or one the app never drew
    /// (a relaunch), does nothing; 1 → 2 → 3 does nothing from the intent that runs on a locked device.
    @Test func tapsThatDontFitSendNothing() async {
        let r = await rig()
        let card = r.panel.screen
        await r.units(500)
        await r.tap(.review)
        await r.tap(.tap(1), unlocked: false)
        if case .review(let review) = r.view { #expect(review.taps == 0, "1 → 2 → 3 needs an unlocked device") }
        await r.tap(.tap(2))
        if case .review(let review) = r.view { #expect(review.taps == 0) }
        await r.tap(.tap(1))
        await r.tap(.tap(3))
        if case .review(let review) = r.view { #expect(review.taps == 0) }
        // The card's Bolus, drawn before all this, is ignored.
        await r.tap(.startBolus, on: card)
        guard case .review = r.view else {
            Issue.record("expected the review still, got \(r.view)")
            return
        }
        await r.tap(.close)
        // A 3 from a screen this run never drew, as after a relaunch: not sent, and said so.
        await r.tap(.tap(3), on: "old-7")
        guard case .result(let result) = r.view else {
            Issue.record("expected a result, got \(r.view)")
            return
        }
        #expect(result.headline == "Not sent" && result.line == LiveActivityFlow.expiredScreenText)
        #expect(await r.entries().isEmpty && r.initiates == 0)
        await r.model.shutdown()
    }

    /// A review left open past its time can only be started over: its taps send nothing.
    @Test func aReviewExpires() async {
        let r = await rig()
        await r.units(1000)
        await r.tap(.review)
        await r.tap(.tap(1))
        await r.phone.run(r.model, for: LiveActivityFlow.reviewLifetime)
        await r.tap(.tap(2))
        await r.tap(.tap(3))
        guard case .review(let review) = r.view else {
            Issue.record("expected the review, got \(r.view)")
            return
        }
        #expect(review.expired)
        #expect(await r.entries().isEmpty && r.initiates == 0)
        await r.model.shutdown()
    }

    /// Off by default, and off under either read-only switch: no button, and a stale Bolus tap is refused
    /// by the composer's own first checks.
    @Test func offOrReadOnlyHasNoBolus() async {
        let r = await rig(bolusing: false)
        #expect(r.view == .idle(.none))
        await r.tap(.startBolus)
        guard case .result(let refused) = r.view else {
            Issue.record("expected a refusal, got \(r.view)")
            return
        }
        #expect(refused.line == AccessPolicy.DenialReason.remoteBolusDisabled.userMessage)
        await r.tap(.close)
        r.model.settings.liveActivityBolusEnabled = true
        r.model.settings.remotesReadOnly = true
        await r.phone.settle(r.model)
        #expect(r.view == .idle(.none))
        r.model.settings.remotesReadOnly = false
        r.model.settings.phoneReadOnly = true
        await r.phone.settle(r.model)
        #expect(r.view == .idle(.none))
        await r.model.shutdown()
    }

    /// The chart's span button steps through the spans and round again, with no unlock, and each tap redraws
    /// the Live Activity at the new span, in the phone's plot range.
    @Test func theSpanButtonCyclesTheChart() async {
        let r = await rig(bolusing: false)
        r.model.settings.glucosePlotCeiling = 350
        await r.phone.settle(r.model)
        var spans: [Int] = []
        for _ in LiveActivityLayout.plotRangeOptions {
            await r.tap(.cycleSpan, unlocked: false)
            await r.phone.settle(r.model)
            spans.append(r.model.settings.liveActivityLayout.plotRangeHours)
            #expect(r.activity.shown.last?.content.layout.plotRangeHours == spans.last)
        }
        #expect(spans == [6, 8, 3])
        #expect(r.activity.shown.last?.content.snapshot.plotBounds.ceiling == 350)
        await r.model.shutdown()
    }

    /// The dial stops at the remote size limit, as the watch's does.
    @Test func theDialStopsAtTheRemoteLimit() async {
        let r = await rig()
        r.model.settings.remoteBolusLimitUnits = 1
        await r.units(1000)
        await r.tap(.adjust(up: true, coarse: false))
        guard case .entry(let entry) = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        #expect(entry.value == "1.00 U" && !entry.canIncrease)
        await r.model.shutdown()
    }

    /// Above target the Live Activity asks whether to correct, each answer naming its whole dose; Carbs
    /// only sends no correction, and the dose delivered is the one the answer named.
    @Test func carbsOnlyFromTheCorrectionQuestion() async {
        let r = await rig { $0.glucose = (220, 60) }
        await r.tap(.startBolus)
        if case .entry(let e) = r.view, e.mode != .carbs { await r.tap(.switchMode) }
        for _ in 0..<3 { await r.tap(.adjust(up: true, coarse: true)) }
        guard case .entry(let entry) = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        #expect(entry.value == "30 g")
        #expect(entry.message == "Correction asked next")
        await r.tap(.review)
        guard case .question(let q) = r.view else {
            Issue.record("expected the question, got \(r.view)")
            return
        }
        #expect(q.ask == "Add a correction?" && q.no == "Carbs only")
        await r.tap(.answer(yes: false))
        guard case .review(let review) = r.view else {
            Issue.record("expected the review, got \(r.view)")
            return
        }
        #expect(review.units == q.noUnits)
        await r.confirm()
        #expect(await r.phone.until(r.model) { await r.entries().count == 1 })
        let entry0 = await r.entries().first
        #expect(entry0.map { formatUnits($0.request.totalUnits) } == q.noUnits)
        #expect(entry0?.request.carbsGrams == 30)
        await r.model.shutdown()
    }

    /// With Auto-accept corrections on, the question isn't asked: the corrected dose goes to the review,
    /// which shows the correction, and the request names the reading it corrected from.
    @Test func theCorrectionQuestionIsAnsweredByTheSetting() async {
        let r = await rig { $0.glucose = (220, 60) }
        r.model.settings.autoAcceptCorrection = true
        await r.tap(.startBolus)
        if case .entry(let e) = r.view, e.mode != .carbs { await r.tap(.switchMode) }
        for _ in 0..<3 { await r.tap(.adjust(up: true, coarse: true)) }
        guard case .entry(let entry) = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        #expect(entry.message == "Correction added (auto)")
        await r.tap(.review)
        guard case .review(let review) = r.view else {
            Issue.record("expected the review with no question, got \(r.view)")
            return
        }
        #expect(review.split?.contains("correction") == true)
        #expect(review.units == entry.preview)
        // Back from the review is the entry: there was no question to go back to.
        await r.tap(.back)
        guard case .entry = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        await r.tap(.review)
        await r.confirm()
        #expect(await r.phone.until(r.model) { await r.entries().count == 1 })
        let sent = await r.entries().first
        #expect(sent?.request.bgMgdl == 220)
        #expect(sent.map { formatUnits($0.request.totalUnits) } == review.units)
        await r.model.shutdown()
    }

    /// A corrected dose over the remote limit is still asked about with the setting on, so the dose without
    /// the correction can be sent.
    @Test func aCorrectionOverTheLimitIsStillAsked() async {
        let r = await rig { $0.glucose = (220, 60) }
        r.model.settings.autoAcceptCorrection = true
        r.model.settings.remoteBolusLimitUnits = 4
        await r.tap(.startBolus)
        if case .entry(let e) = r.view, e.mode != .carbs { await r.tap(.switchMode) }
        for _ in 0..<3 { await r.tap(.adjust(up: true, coarse: true)) }
        await r.tap(.review)
        guard case .question(let q) = r.view else {
            Issue.record("expected the correction question, got \(r.view)")
            return
        }
        #expect(q.ask == "Add a correction?")
        await r.model.shutdown()
    }

    /// A stale reading is still asked about with the setting on: it answers only the correction question.
    @Test func aStaleReadingIsStillAskedWithTheSettingOn() async {
        let r = await rig { $0.glucose = (220, 9 * 60) }
        r.model.settings.autoAcceptCorrection = true
        await r.tap(.startBolus)
        if case .entry(let e) = r.view, e.mode != .carbs { await r.tap(.switchMode) }
        for _ in 0..<3 { await r.tap(.adjust(up: true, coarse: true)) }
        await r.tap(.review)
        guard case .question(let q) = r.view else {
            Issue.record("expected the stale-reading question, got \(r.view)")
            return
        }
        #expect(q.ask == "Include it?")
        await r.model.shutdown()
    }

    /// A stale reading the composer may still include is asked about, as the watch asks it: Include sends
    /// the reading it named, and the dose corrected from it is delivered.
    @Test func aStaleReadingIsIncludedOnlyWhenChosen() async {
        let r = await rig { $0.glucose = (220, 9 * 60) }
        await r.tap(.startBolus)
        if case .entry(let e) = r.view, e.mode != .carbs { await r.tap(.switchMode) }
        for _ in 0..<3 { await r.tap(.adjust(up: true, coarse: true)) }
        guard case .entry(let entry) = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        #expect(entry.message == "Stale CGM: asked next")
        await r.tap(.review)
        guard case .question(let q) = r.view else {
            Issue.record("expected the question, got \(r.view)")
            return
        }
        #expect(q.ask == "Include it?" && q.yes == "Include" && q.detail.hasPrefix("Stale CGM"))
        await r.tap(.answer(yes: true))
        guard case .review(let review) = r.view else {
            Issue.record("expected the review, got \(r.view)")
            return
        }
        #expect(review.units == q.yesUnits)
        await r.confirm()
        #expect(await r.phone.until(r.model) { await r.entries().count == 1 })
        let sent = await r.entries().first
        #expect(sent.map { formatUnits($0.request.totalUnits) } == q.yesUnits)
        #expect(sent?.request.bgMgdl == 220)
        await r.model.shutdown()
    }

    /// With little insulin left the phone asks to confirm: the Live Activity shows it, Go on returns to
    /// the 1 → 2 → 3 confirm, and only that second request goes to the pump.
    @Test func lowInsulinIsConfirmedThenSent() async {
        let r = await rig { $0.reservoirUnits = 1 }
        await r.units(500)
        await r.tap(.review)
        await r.confirm()
        guard case .confirm(let confirm) = r.view else {
            Issue.record("expected the confirmation, got \(r.view)")
            return
        }
        #expect(confirm.title == "Low insulin")
        #expect(confirm.goOn == "Go on: 0.50 U")
        #expect(await r.entries().isEmpty && r.initiates == 0)
        await r.tap(.goOn)
        guard case .review(let again) = r.view else {
            Issue.record("expected the review again, got \(r.view)")
            return
        }
        #expect(again.taps == 0)
        await r.confirm()
        #expect(await r.result("Delivered"))
        #expect(await r.entries().count == 1 && r.initiates == 1)
        await r.model.shutdown()
    }

    /// Cancel while delivering stops it, and needs no unlocked device.
    @Test func cancelStopsTheDelivery() async {
        let r = await rig { $0.deliveryMilliunitsPerSecond = 10 }
        await r.units(2000)
        await r.tap(.review)
        await r.confirm()
        #expect(await r.result("Delivering…"))
        guard case .result(let going) = r.view else { return }
        #expect(going.button == .cancel)
        await r.tap(.cancelBolus, unlocked: false)
        #expect(await r.result("Stopped"))
        await r.model.shutdown()
    }

    /// A cancel tapped while the dose is still being composed stops it there and asks the pump nothing: on a Mobi
    /// running an extended bolus's later part, a cancel naming no bolus would stop that instead.
    @Test func aCancelWhileTheDoseIsComposedLeavesALaterPartRunning() async throws {
        let r = await rig(mobi: true)
        let flow = BolusFlow(model: r.model)
        flow.mode = .units
        flow.unitsTyped("2")
        await r.phone.driving(r.model) { await flow.confirm() }
        await r.phone.driving(r.model) { await flow.deliver(extended: .initial) }
        await r.phone.driving(r.model) { await flow.deliver(extended: .initial) }
        #expect(r.pump.activeExtended != nil)
        await r.phone.run(r.model, for: r.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        await r.model.refreshBolusBlock()
        #expect(r.model.bolusBlock == nil, "a bolus may go beside the later part")

        await r.units(500)
        await r.tap(.review)
        await r.tap(.tap(1))
        await r.tap(.tap(2))
        let model = r.model
        let third = r.drawnTap(.tap(3))
        var done = false
        // The third tap sends. The calculator's read answers late and the pump's clock stands still, so the dose
        // waits in its compose for the cancel.
        r.pump.answers[MessageKey(BolusCalcDataSnapshotRequest.self)] = .late(seconds: 5)
        Task { @MainActor in
            await model.liveActivityTapped(third, unlocked: true)
            done = true
        }
        for _ in 0..<50 { await Task.yield() }
        guard case .result(let sending) = r.view, sending.headline == "Sending…" else {
            Issue.record("expected the dose being sent, got \(r.view)")
            return
        }
        let cancelScreen = r.panel.screen
        await r.tap(.cancelBolus, unlocked: false)
        // Shown as cancelling while the compose finishes.
        if case .result(let held) = r.view, held.headline == "Sending…" { #expect(held.button == .cancelling) }
        r.pump.answers[MessageKey(BolusCalcDataSnapshotRequest.self)] = nil
        for _ in 0..<120 where !done { await r.phone.run(model, for: 1) }
        #expect(await r.result("Not delivered"))
        #expect(r.pump.activeExtended != nil, "the later part goes on")
        #expect(r.initiates == 1, "only the extended bolus was sent")
        // A copy of the cancel tap arriving after the compose returned is the same press: it stops nothing.
        let copy = LiveActivityTap(screen: cancelScreen, action: .cancelBolus)
        await r.phone.run(model, for: 60, step: 1)
        await r.deliver(copy, unlocked: false)
        await r.phone.run(model, for: 5)
        #expect(r.pump.activeExtended != nil, "a late copy of the cancel leaves the later part")
        await model.shutdown()
    }

    /// A Mobi running a bolus all now beside an extended bolus's later part, both from the phone's own flows: the
    /// Live Activity's dose is the one going on top.
    func besideALaterPart() async throws -> Rig {
        let r = await rig(mobi: true) { $0.deliveryMilliunitsPerSecond = 20 }
        let flow = BolusFlow(model: r.model)
        flow.mode = .units
        flow.unitsTyped("2")
        await r.phone.driving(r.model) { await flow.confirm() }
        await r.phone.driving(r.model) { await flow.deliver(extended: .initial) }
        await r.phone.driving(r.model) { await flow.deliver(extended: .initial) }
        await r.phone.run(r.model, for: r.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        await r.model.refreshBolusBlock()
        await r.units(2000)
        await r.tap(.review)
        await r.confirm()
        #expect(await r.result("Delivering…"))
        #expect(r.pump.activeBolus != nil && r.pump.activeExtended != nil)
        return r
    }

    /// One cancel tap that iOS delivers twice at once stops the bolus it was for, never the later part beside it.
    @Test func aCancelTapDeliveredTwiceTogetherStopsOnlyItsBolus() async throws {
        let r = try await besideALaterPart()
        await r.tapDeliveredTwice(.cancelBolus, together: true, unlocked: false)
        await r.phone.run(r.model, for: 5)
        #expect(r.pump.activeBolus == nil)
        #expect(r.pump.activeExtended != nil, "the later part goes on")
        await r.model.shutdown()
    }

    /// The same tap's second copy coming after the first was answered is for the same bolus: it stops nothing
    /// more, though the session no longer follows the stopped bolus and a cancel naming none would find the later
    /// part.
    @Test func aCancelTapsLateCopyStopsNothingMore() async throws {
        let r = try await besideALaterPart()
        let tap = r.drawnTap(.cancelBolus)
        await r.deliver(tap, unlocked: false)
        #expect(r.pump.activeBolus == nil)
        await r.phone.run(r.model, for: 60, step: 1)
        let cancels = r.pump.arrivals(of: CancelBolusRequest.self).count
        await r.deliver(tap, unlocked: false)
        await r.phone.run(r.model, for: 5)
        #expect(r.pump.activeExtended != nil, "a copy of the first tap stops nothing more")
        #expect(r.panel.screen != tap.screen)
        #expect(r.pump.arrivals(of: CancelBolusRequest.self).count <= cancels + 1, "at most its own bolus again")
        // The stopped bolus is settled while the later part runs, though the pump's log hasn't been read on this
        // pairing yet: its card doesn't stay on "Delivering…", and can be closed.
        guard case .result(let shown) = r.view else {
            Issue.record("expected the stopped bolus's result, got \(r.view)")
            return
        }
        #expect(shown.button == .done, "settled: \(shown.headline)")
        await r.tap(.close)
        #expect(r.view == .idle(.cancel), "the card offers Cancel for the later part")
        await r.model.shutdown()
    }

    /// A Cancel from a result card drawn before the app relaunched (iOS leaves the card frozen on screen) names
    /// its own request: after that bolus has ended it stops nothing, never the later part beside it, though the
    /// relaunched app never drew that card.
    @Test func aCancelFromACardDrawnBeforeARelaunchLeavesTheLaterPart() async throws {
        let r = try await besideALaterPart()
        let tap = r.drawnTap(.cancelBolus)
        #expect(tap.drawn != nil)
        r.model.liveActivityFlowStorage = nil
        #expect(r.panel.screen != tap.screen, "a new run, with screens of its own")
        _ = await r.phone.until(r.model) { r.pump.activeBolus == nil }
        await r.phone.run(r.model, for: 10, step: 1)
        let cancels = r.pump.arrivals(of: CancelBolusRequest.self).count
        await r.deliver(tap, unlocked: false)
        await r.phone.run(r.model, for: 5)
        #expect(r.pump.activeExtended != nil, "the tap was for the bolus that ended")
        #expect(r.pump.arrivals(of: CancelBolusRequest.self).count == cancels)
        await r.model.shutdown()
    }

    /// A tap from a bolus's own result, arriving after that bolus has ended (drawn before, or slow to wake the
    /// app), is for that bolus: it stops nothing, never the later part beside it.
    @Test func aTapFromABolussResultAfterItEndedLeavesTheLaterPart() async throws {
        let r = try await besideALaterPart()
        let tap = r.drawnTap(.cancelBolus)
        _ = await r.phone.until(r.model) { r.pump.activeBolus == nil }
        await r.phone.run(r.model, for: 10, step: 1)
        #expect(r.pump.activeBolus == nil)
        #expect(await r.result("Delivered"))
        let cancels = r.pump.arrivals(of: CancelBolusRequest.self).count
        await r.deliver(tap, unlocked: false)
        await r.phone.run(r.model, for: 5)
        #expect(r.pump.activeExtended != nil, "the tap was for the bolus that ended")
        #expect(r.pump.arrivals(of: CancelBolusRequest.self).count == cancels)
        await r.model.shutdown()
    }

    /// After a link drop the bolus all now and the extended bolus beside it are unknown, but the extended one may
    /// still run: a cancel tap delivered twice, the copy after the first was answered, stops only one.
    @Test func afterALinkDropATapDeliveredTwiceStopsOnlyOne() async throws {
        let r = try await besideALaterPart()
        r.phone.mock.transport.drop()
        _ = await r.phone.until(r.model) { r.model.pump.link == .connected }
        await r.phone.run(r.model, for: 10)
        await r.model.refreshBolusBlock()
        let tap = r.drawnTap(.cancelBolus)
        await r.deliver(tap, unlocked: false)
        #expect(r.pump.activeBolus == nil)
        await r.phone.run(r.model, for: 60, step: 1)
        await r.deliver(tap, unlocked: false)
        await r.phone.run(r.model, for: 5)
        #expect(r.pump.activeExtended != nil, "the later part goes on")
        await r.model.shutdown()
    }

    /// The Live Activity's refusal before a bolus uses the connected pump's words: a Mobi's unknown outcome is
    /// checked in faBolus, not on a pump screen it hasn't got.
    @Test func cantBolusUsesThePumpsWords() async throws {
        let r = await rig(mobi: true)
        r.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        await r.units(1000)
        await r.tap(.review)
        await r.confirm()
        await r.phone.run(r.model, for: 5 * 60, step: 5)
        await r.model.refreshBolusBlock()
        guard case .unknownOutcome? = r.model.bolusBlock else {
            Issue.record("expected the unknown-outcome block, got \(String(describing: r.model.bolusBlock))")
            return
        }
        await r.tap(.close)
        await r.tap(.startBolus)
        guard case .result(let refused) = r.view else {
            Issue.record("expected the refusal, got \(r.view)")
            return
        }
        #expect(refused.headline == "Can't bolus")
        #expect(refused.line == PumpWording(.mobi).unknownOutcomeBlock)
        #expect(refused.line != PumpWording(.tslimX2).unknownOutcomeBlock)
        await r.model.shutdown()
    }

    /// A cancel tap, run to the session's last answer. The flow waits between tries in real time, so the
    /// pump's clock runs until it returns.
    func cancelToTheEnd(_ r: Rig) async {
        let model = r.model
        let screen = r.panel.screen
        var done = false
        Task { @MainActor in
            await model.liveActivityTapped(LiveActivityTap(screen: screen, action: .cancelBolus), unlocked: false)
            done = true
        }
        for _ in 0..<2000 where !done { await r.phone.run(model, for: 0.1, step: 0.1) }
        #expect(done)
    }

    /// A cancel the pump never confirms leaves Cancel to tap again, and the bolus isn't shown stopped; once
    /// the bolus ends, the next one (from the phone, on the card) offers Cancel too, not a held "Cancelling".
    @Test func aCancelWithNoDefiniteAnswerLeavesCancelTappable() async {
        let r = await rig { $0.deliveryMilliunitsPerSecond = 10 }
        await r.units(2000)
        await r.tap(.review)
        await r.confirm()
        #expect(await r.result("Delivering…"))
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = .error(code: 1, drops: false)
        await cancelToTheEnd(r)
        guard case .result(let going) = r.view else {
            Issue.record("expected the result, got \(r.view)")
            return
        }
        #expect(going.headline == "Delivering…", "not shown as stopped")
        #expect(going.button == .cancel, "Cancel can be tapped again")
        #expect(going.note != nil, "it says to use the pump")
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = nil
        // The bolus goes on for most of its 200 s (and the pump's wait before it starts) after the cancel's
        // retries, which wait on the scripted clock. A delivered result leaves the card a minute after it
        // settles: so the bolus's end is waited for in the ledger, and then the card shows it delivered or has
        // already gone back to Bolus, never "Delivering…".
        var delivered = false
        for _ in 0..<400 where !delivered {
            if case .delivered? = await r.entries().first?.outcome {
                delivered = true
            } else {
                await r.phone.run(r.model, for: 1)
            }
        }
        #expect(delivered)
        await r.phone.run(r.model, for: 2)
        if case .result(let shown) = r.view {
            #expect(shown.headline == "Delivered")
            await r.tap(.close)
        }
        #expect(r.view == .idle(.bolus))

        // Cancelled from the card, with no answer, during a bolus from the phone.
        let flow = BolusFlow(model: r.model)
        flow.mode = .units
        flow.unitsTyped("2")
        await r.phone.driving(r.model) { await flow.confirm() }
        await r.phone.driving(r.model) { await flow.deliver() }
        #expect(await r.phone.until(r.model) { r.view == .idle(.cancel) })
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = .error(code: 1, drops: false)
        await cancelToTheEnd(r)
        #expect(r.view == .idle(.cancel), "Cancel can be tapped again")
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = nil
        // Again most of a 200 s bolus to go.
        var ended = false
        for _ in 0..<400 where !ended {
            if r.view == .idle(.bolus) { ended = true } else { await r.phone.run(r.model, for: 1) }
        }
        #expect(ended)
        _ = await r.phone.until(r.model) { r.model.bolusBlock == nil }
        // The next bolus offers Cancel.
        let next = BolusFlow(model: r.model)
        next.mode = .units
        next.unitsTyped("2")
        await r.phone.driving(r.model) { await next.confirm() }
        await r.phone.driving(r.model) { await next.deliver() }
        #expect(await r.phone.until(r.model) { r.view != .idle(.bolus) })
        #expect(r.view == .idle(.cancel))
        await r.model.shutdown()
    }

    /// A bolus that ends while its cancel is still with the session doesn't end that cancel: a tap then is
    /// folded into the one running (it returns at once) rather than starting a second cancel beside it.
    @Test func oneCancelAtATimeEvenAfterTheBolusEnds() async throws {
        let r = await rig { $0.deliveryMilliunitsPerSecond = 10 }
        await r.units(2000)
        await r.tap(.review)
        await r.confirm()
        #expect(await r.result("Delivering…"))
        let key = try #require(await r.entries().first?.request.ledgerKey)
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = .silent
        let model = r.model
        let screen = r.panel.screen
        var firstDone = false
        Task { @MainActor in
            await model.liveActivityTapped(LiveActivityTap(screen: screen, action: .cancelBolus), unlocked: false)
            firstDone = true
        }
        #expect(await r.phone.until(model) { r.pump.arrivals(of: CancelBolusRequest.self).count == 1 })
        #expect(!firstDone)
        r.flow.outcomeChanged(key, .delivered(units: 2))
        var secondDone = false
        let again = LiveActivityTap(screen: r.panel.screen, action: .cancelBolus)
        Task { @MainActor in
            await model.liveActivityTapped(again, unlocked: false)
            secondDone = true
        }
        await r.phone.settle(model)
        #expect(secondDone, "folded into the cancel already running")
        #expect(!firstDone)
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = nil
        for _ in 0..<2000 where !firstDone { await r.phone.run(model, for: 0.1, step: 0.1) }
        #expect(firstDone)
        await model.shutdown()
    }

    /// A cancel left without an answer is tried again only while the bolus it was for is still the one
    /// going: once that one ends and a newer one starts, the old tap's retries don't stop the newer one.
    @Test func aCancelsRetryNeverStopsANewerBolus() async {
        // The bolus started on the pump reaches the phone with its notice: status is read every 4 minutes.
        let r = await rig {
            $0.deliveryMilliunitsPerSecond = 10
            $0.raisesNotices = true
        }
        r.pump.startBolus(id: 9001, milliunits: 5000)
        #expect(await r.phone.until(r.model) { r.view == .idle(.cancel) })
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = .error(code: 1, drops: false)
        let model = r.model
        let screen = r.panel.screen
        var done = false
        Task { @MainActor in
            await model.liveActivityTapped(LiveActivityTap(screen: screen, action: .cancelBolus), unlocked: false)
            done = true
        }
        for _ in 0..<200 where r.pump.arrivals(of: CancelBolusRequest.self).isEmpty {
            await r.phone.run(model, for: 0.1, step: 0.1)
        }
        // The first bolus ends and another starts on the pump; the pump would now act on a cancel.
        r.pump.stopBolus(completionStatus: 3)
        r.pump.startBolus(id: 9002, milliunits: 5000)
        r.pump.answers[MessageKey(CancelBolusRequest.self)] = nil
        for _ in 0..<2000 where !done { await r.phone.run(model, for: 0.1, step: 0.1) }
        #expect(done)
        #expect(r.pump.activeBolus?.id == 9002)
        #expect(r.pump.activeBolus?.stop == nil, "the newer bolus wasn't stopped")
        await model.shutdown()
    }

    /// The session's answer can be older than the dose's outcome already recorded (its events came while the
    /// result had no key yet): the result shows the recorded outcome, never "Delivering…" for good.
    @Test func aLateAnswerShowsTheRecordedOutcome() async throws {
        let r = await rig()
        await r.units(1000)
        await r.tap(.review)
        await r.confirm()
        #expect(await r.result("Delivered"))
        let key = try #require(await r.entries().first?.request.ledgerKey)
        await r.flow.showCurrent(.delivering, key: key, units: 1)
        guard case .result(let shown) = r.view else {
            Issue.record("expected the result, got \(r.view)")
            return
        }
        #expect(shown.headline == "Delivered")
        await r.model.shutdown()
    }

    /// An outcome the app lost track of says to check the pump, and no bolus starts from the Live Activity
    /// until it's settled. The pump acted on the lost reply, so the card offers to cancel what it delivers.
    @Test func anUnknownOutcomeBlocks() async {
        let r = await rig { $0.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: true)] }
        await r.units(500)
        await r.tap(.review)
        await r.confirm()
        #expect(await r.result("Outcome unknown"))
        guard case .unknownOutcome = r.model.bolusBlock else {
            Issue.record("expected the unknown outcome to block, got \(String(describing: r.model.bolusBlock))")
            return
        }
        await r.tap(.close)
        #expect(r.view != .idle(.bolus))
        await r.tap(.startBolus)
        guard case .result(let refused) = r.view else {
            Issue.record("expected a refusal, got \(r.view)")
            return
        }
        #expect(refused.headline == "Can't bolus")
        #expect(await r.entries().count == 1 && r.initiates == 1)
        await r.model.shutdown()
    }

    /// The card shows the pump's alert and opens it. Clear on pump is offered only where the watch offers
    /// it: not on a pump whose clears haven't been seen to work (the phone's first try is its own), and then
    /// it clears through the session.
    @Test func anAlertIsShownAndClearedAsTheWatchWould() async throws {
        // The alert raised again reaches the phone with its notice: alerts are read on no timer.
        let r = await rig {
            $0.alertBitmap = 1 << 7
            $0.raisesNotices = true
        }
        _ = await r.phone.until(r.model) { r.flow.alertSummary != nil }
        #expect(r.flow.alertSummary?.count == 1)
        await r.tap(.showAlerts)
        guard case .alert(let untried) = r.view else {
            Issue.record("expected the alert, got \(r.view)")
            return
        }
        #expect(!untried.title.isEmpty)
        #expect(!untried.canClear, "a pump not yet known is the phone's to try first")
        await r.tap(.clearAlert)
        #expect(r.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
        await r.tap(.close)
        // The phone's own clear shows this pump acts on one; the alert, raised again, may be cleared remotely.
        let alert = try #require(r.model.pump.alerts?.value.first)
        var outcome: DismissOutcome?
        await r.phone.driving(r.model) { outcome = await r.model.dismiss(alert) }
        #expect(outcome == .cleared)
        _ = await r.phone.until(r.model) { r.flow.alertSummary == nil }
        r.pump.alertBitmap = 1 << 7
        _ = await r.phone.until(r.model) { r.flow.alertSummary != nil }
        await r.tap(.showAlerts)
        guard case .alert(let card) = r.view else {
            Issue.record("expected the alert, got \(r.view)")
            return
        }
        #expect(card.canClear)
        // Delivered twice, as a tap from a Mac is: the pump is asked once.
        await r.tapDeliveredTwice(.clearAlert, together: true)
        #expect(r.view == .idle(.bolus))
        #expect(r.flow.alertSummary == nil)
        #expect(r.pump.arrivals(of: DismissNotificationRequest.self).count == 2)
        // The phone's notification for it goes with it: the Live Activity never alerts on its own, so the
        // alert was announced once, and is withdrawn once the pump's list no longer has it.
        _ = await r.phone.until(r.model) {
            await r.phone.notifications.removed.contains(AlertEngine.pumpAlertIdentifier(alert))
        }
        #expect(await r.phone.notifications.removed.contains(AlertEngine.pumpAlertIdentifier(alert)))
        await r.model.shutdown()
    }

    /// An alert cleared somewhere else while its screen is open takes the Live Activity back to the card,
    /// whose Bolus then works.
    @Test func anAlertClearedElsewhereLeavesAWorkingCard() async throws {
        let r = await rig { $0.alertBitmap = 1 << 7 }
        _ = await r.phone.until(r.model) { r.flow.alertSummary != nil }
        await r.tap(.showAlerts)
        guard case .alert = r.view else {
            Issue.record("expected the alert, got \(r.view)")
            return
        }
        let alert = try #require(r.model.pump.alerts?.value.first)
        await r.phone.driving(r.model) { _ = await r.model.dismiss(alert) }
        _ = await r.phone.until(r.model) { r.flow.alertSummary == nil }
        #expect(r.view == .idle(.bolus))
        await r.tap(.startBolus)
        guard case .entry = r.view else {
            Issue.record("expected the entry, got \(r.view)")
            return
        }
        await r.model.shutdown()
    }

    /// Carbs only to a stale reading sends no glucose: the reading had no part in the dose.
    @Test func carbsOnlyToAStaleReadingNamesNoGlucose() async {
        let r = await rig { $0.glucose = (220, 9 * 60) }
        await r.tap(.startBolus)
        if case .entry(let e) = r.view, e.mode != .carbs { await r.tap(.switchMode) }
        for _ in 0..<3 { await r.tap(.adjust(up: true, coarse: true)) }
        await r.tap(.review)
        guard case .question(let q) = r.view else {
            Issue.record("expected the question, got \(r.view)")
            return
        }
        await r.tap(.answer(yes: false))
        await r.confirm()
        #expect(await r.phone.until(r.model) { await r.entries().count == 1 })
        let sent = await r.entries().first
        #expect(sent.map { formatUnits($0.request.totalUnits) } == q.noUnits)
        #expect(sent?.request.bgMgdl == nil)
        await r.model.shutdown()
    }

    /// A Live Activity update with a long alert and a busy screen still fits ActivityKit's limit.
    @Test func theContentFitsWithTheControls() throws {
        var layout = LiveActivityLayout()
        layout.plotRangeHours = 8
        layout.fields = LiveActivityField.allCases
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<576).map { StatusSnapshot.Point(t: now.addingTimeInterval(Double(-$0 * 75)), mgdl: 100 + $0) }
        let snapshot = StatusSnapshot(
            connected: true, publishedAt: now, recent: points.reversed(), plotFloorMgdl: 50, plotCeilingMgdl: 400)
        let long = String(repeating: "x", count: 180)
        let panel = LiveActivityPanel(
            screen: "abcdef-123",
            view: .alert(
                .init(
                    title: String(repeating: "t", count: 64), body: long, critical: true, position: "1 of 3",
                    canClear: true, note: "No answer from pump")))
        let content = LiveActivityContent.make(
            from: snapshot, layout: layout, panel: panel,
            alerts: LiveActivityAlerts(topTitle: String(repeating: "t", count: 64), topCritical: true, count: 3),
            now: now)
        let size = try JSONEncoder().encode(content).count
        #expect(size < LiveActivityContent.sizeLimit, "encoded size \(size)")
    }

    /// A layout saved before the compact choice and the bolus controls existed still reads, keeping the
    /// user's choices: the old Bolus pill's key is dropped and the compact view is the trend arrow.
    /// A long span is thinned to the cap, but the newest 35 minutes stay whole, so the 30-minute change is
    /// worked out from the real reading 30 minutes back.
    @Test func aLongSpanKeepsTheLastHalfHourWhole() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<96).reversed().map {
            StatusSnapshot.Point(t: now.addingTimeInterval(Double(-$0 * 300)), mgdl: 100 + (95 - $0))
        }
        var layout = LiveActivityLayout()
        layout.plotRangeHours = 8
        let content = LiveActivityContent.make(
            from: StatusSnapshot(connected: true, publishedAt: now, recent: points), layout: layout, now: now)
        let kept = content.snapshot.recent
        #expect(kept.count == LiveActivityContent.maxPoints)
        #expect(kept.map(\.t) == kept.map(\.t).sorted())
        #expect(kept.first == points.first && kept.last == points.last)
        #expect(Array(kept.suffix(8)) == Array(points.suffix(8)))
        #expect(LiveActivityMetrics.delta(kept, now: now) == LiveActivityMetrics.delta(points, now: now))
    }

    /// Readings every minute: still within the cap, with the reading 30 minutes back kept, so the change
    /// matches the one worked out from every reading.
    @Test func denseReadingsStillFitAndKeepTheChange() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<480).reversed().map {
            StatusSnapshot.Point(t: now.addingTimeInterval(Double(-$0 * 60)), mgdl: 100 + (479 - $0) % 97)
        }
        var layout = LiveActivityLayout()
        layout.plotRangeHours = 8
        let kept = LiveActivityContent.make(
            from: StatusSnapshot(connected: true, publishedAt: now, recent: points), layout: layout, now: now
        ).snapshot.recent
        #expect(kept.count <= LiveActivityContent.maxPoints)
        #expect(kept.map(\.t) == kept.map(\.t).sorted())
        #expect(kept.last == points.last)
        #expect(LiveActivityMetrics.delta(kept, now: now) == LiveActivityMetrics.delta(points, now: now))
    }

    /// A span saved before the current options becomes the nearest of them.
    @Test func anOldSpanBecomesTheNearestOption() throws {
        let suite = "span-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (old, now) in [(1, 3), (2, 3), (4, 3), (6, 6), (12, 8), (24, 8)] {
            var layout = LiveActivityLayout()
            layout.plotRangeHours = old
            defaults.set(try JSONEncoder().encode(layout), forKey: AppSettings.Key.liveActivityLayout.rawValue)
            #expect(AppSettings(defaults: defaults).liveActivityLayout.plotRangeHours == now, "\(old) h")
        }
    }

    @Test func anOlderSavedLayoutStillReads() throws {
        let saved = Data(
            #"{"style":"classic","fields":["glucose","iob"],"topRight":"iob","plotRangeHours":3,"plotFloorMgdl":40,"plotCeilingMgdl":300,"showXAxisLine":true,"showYAxisLine":false,"showXAxisTicks":false,"showYAxisTicks":false,"showRangeLines":true,"showBolusShortcut":true}"#
                .utf8)
        let layout = try JSONDecoder().decode(LiveActivityLayout.self, from: saved)
        #expect(layout.style == .classic && layout.plotRangeHours == 3 && layout.showRangeLines)
        #expect(layout.compact == nil)
    }

    /// A tap survives its trip through the intent's text parameter.
    @Test func aTapRoundTrips() {
        let tap = LiveActivityTap(screen: "abc-1", action: .adjust(up: true, coarse: false))
        #expect(LiveActivityTap(encoded: tap.encoded) == tap)
        #expect(LiveActivityTap(encoded: "nonsense") == nil)
        #expect(LiveActivityAction.cancelBolus.needsUnlock == false)
        #expect(LiveActivityAction.tap(3).needsUnlock)
    }

    /// Only what sends insulin or changes the pump needs an unlocked device; choosing the dose doesn't, so a
    /// locked phone doesn't ask for Face ID at every − and +.
    @Test func onlyTheConfirmAndPumpChangesNeedAnUnlock() {
        let gated: [LiveActivityAction] = [.tap(1), .tap(2), .tap(3), .goOn, .clearAlert]
        let open: [LiveActivityAction] = [
            .startBolus, .switchMode, .adjust(up: true, coarse: false), .review, .answer(yes: true), .back, .close,
            .cancelBolus, .showAlerts, .nextAlert, .cycleSpan
        ]
        #expect(gated.allSatisfy { $0.needsUnlock })
        #expect(!open.contains { $0.needsUnlock })
    }

    /// − and + and the mode switch keep the screen, but a step applies only to the value it was drawn on: a
    /// second tap from the picture drawn before the first (iOS hadn't redrawn yet, or delivered the tap twice)
    /// changes nothing, so a dose is never raised by a repeat. A step from the redrawn picture counts.
    @Test func aStepFromAnOlderPictureChangesNothing() async {
        let r = await rig()
        await r.tap(.startBolus)
        let before = r.drawnTap(.adjust(up: true, coarse: true))
        await r.deliver(before, unlocked: false)
        guard case .entry(let once) = r.view else {
            Issue.record("not on the entry screen")
            return
        }
        await r.deliver(before, unlocked: false)
        guard case .entry(let again) = r.view else {
            Issue.record("not on the entry screen")
            return
        }
        #expect(again.value == once.value, "the tap drawn before the first step didn't step again")
        #expect(r.panel.screen == before.screen)
        await r.tap(.adjust(up: true, coarse: true), unlocked: false)
        guard case .entry(let redrawn) = r.view else {
            Issue.record("not on the entry screen")
            return
        }
        #expect(redrawn.value != once.value, "a tap from the redrawn picture steps")
        // A tap with no picture (encoded before taps carried one) moves nothing.
        await r.deliver(LiveActivityTap(screen: r.panel.screen, action: .adjust(up: true, coarse: false)))
        if case .entry(let unchanged) = r.view { #expect(unchanged.value == redrawn.value) }
        await r.model.shutdown()
    }

    /// iOS runs a tap relayed from a Mac twice on the phone (the same message, decoded twice). Each counts
    /// once: + adds one carb increment, +10 adds 10 g, the units steps one step, the mode switch switches once.
    @Test func aTapDeliveredTwiceCountsOnce() async {
        let r = await rig()
        r.model.settings.carbIncrement = 5
        r.model.settings.bolusIncrement = 0.05
        r.model.settings.defaultBolusMode = .carbs
        await r.tap(.startBolus)
        func shown() -> LiveActivityPanel.Entry? {
            if case .entry(let e) = r.view { return e }
            return nil
        }
        #expect(shown()?.mode == .carbs)
        await r.tapDeliveredTwice(.adjust(up: true, coarse: false))
        #expect(shown()?.value == "5 g")
        await r.tapDeliveredTwice(.adjust(up: true, coarse: true))
        #expect(shown()?.value == "15 g")
        await r.tapDeliveredTwice(.adjust(up: false, coarse: false), together: true)
        #expect(shown()?.value == "10 g")
        await r.tapDeliveredTwice(.switchMode)
        #expect(shown()?.mode == .units)
        await r.tapDeliveredTwice(.adjust(up: true, coarse: true))
        #expect(shown()?.value == "1.00 U")
        await r.tapDeliveredTwice(.adjust(up: true, coarse: false), together: true)
        #expect(shown()?.value == "1.05 U")
        await r.model.shutdown()
    }

    /// 1 → 2 → 3 with each tap delivered twice: a repeat neither counts again nor starts the count over, and
    /// the dose goes once, through the ledger as any other.
    @Test func aConfirmDeliveredTwiceSendsOnce() async {
        let r = await rig()
        await r.units(1000)
        await r.tap(.review)
        await r.tapDeliveredTwice(.tap(1))
        await r.tapDeliveredTwice(.tap(2))
        guard case .review(let counted) = r.view else {
            Issue.record("expected the review, got \(r.view)")
            return
        }
        #expect(counted.taps == 2)
        #expect(r.initiates == 0)
        await r.tapDeliveredTwice(.tap(3), together: true)
        #expect(await r.result("Delivered"))
        #expect(await r.entries().count == 1)
        #expect(r.initiates == 1)
        await r.model.shutdown()
    }

    /// A card that fell behind (an update iOS dropped) still catches up: a tap drawn on the old value is
    /// ignored, but the app sends the current screen again, so the next tap is drawn on the right value.
    @Test func anIgnoredStaleTapRepublishesTheCurrentScreen() async {
        let r = await rig()
        r.model.settings.carbIncrement = 5
        r.model.settings.defaultBolusMode = .carbs
        await r.tap(.startBolus)
        let behind = r.drawnTap(.adjust(up: true, coarse: false))
        await r.tap(.adjust(up: true, coarse: false))
        guard case .entry(let current) = r.view else {
            Issue.record("not on the entry screen")
            return
        }
        let sent = r.activity.shown.count
        await r.deliver(behind)
        #expect(r.activity.shown.count == sent + 1, "the ignored tap was answered with an update")
        guard case .entry(let republished)? = r.activity.shown.last?.content.panel?.view else {
            Issue.record("the update had no entry screen")
            return
        }
        #expect(republished.value == current.value && republished.position == current.position)
        await r.tap(.adjust(up: true, coarse: false))
        if case .entry(let next) = r.view {
            #expect(next.value != current.value, "a tap from the caught-up card steps")
        }
        // The span button too: one drawn on an old span is ignored and answered with the current one.
        let staleSpan = LiveActivityTap(screen: r.panel.screen, action: .cycleSpan, drawn: "999")
        let before = r.activity.shown.count
        await r.deliver(staleSpan, unlocked: false)
        #expect(r.activity.shown.count == before + 1)
        await r.model.shutdown()
    }

    /// The chart's span button delivered twice steps one span.
    @Test func aSpanTapDeliveredTwiceStepsOnce() async {
        let r = await rig(bolusing: false)
        let start = r.model.settings.liveActivityLayout.plotRangeHours
        await r.tapDeliveredTwice(.cycleSpan, unlocked: false)
        let options = LiveActivityLayout.plotRangeOptions
        #expect(r.model.settings.liveActivityLayout.plotRangeHours == (options.first { $0 > start } ?? options[0]))
        await r.model.shutdown()
    }

    /// Every tap reaches ActivityKit, one from an old screen too, so iOS's pending look always clears.
    @Test func everyTapChangesWhatIsSent() async {
        let r = await rig()
        await r.tap(.startBolus)
        let before = r.panel
        await r.model.liveActivityTapped(LiveActivityTap(screen: "old-0", action: .review), unlocked: false)
        #expect(r.panel.view == before.view)
        #expect(r.panel != before)
    }
}
