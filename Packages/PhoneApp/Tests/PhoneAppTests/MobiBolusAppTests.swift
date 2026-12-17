import Foundation
import PumpScript
import PumpSession
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The phone's bolus flow over the scripted Mobi, under a test-only support that delivers to it: the
/// extended bolus the review offers (confirmed twice), and an unknown outcome cleared in the app beside a
/// fresh read of the pump.
@MainActor
@Suite struct MobiBolusAppTests {
    private func connected(_ profile: ScriptedPump.Profile) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.deliversToMobi = true
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        // The link has held (a Mobi's hold is 20 s), so the delivery's untested commands may go out.
        await phone.run(model, for: 25)
        return (phone, model)
    }

    private func review(_ flow: BolusFlow, _ phone: Phone, _ model: AppModel, units: String) async -> ComposedDose? {
        flow.mode = .units
        flow.unitsTyped(units)
        await phone.driving(model) { await flow.confirm() }
        guard case .review(let dose) = flow.phase else {
            Issue.record("expected the review, got \(flow.phase)")
            return nil
        }
        return dose
    }

    /// The review offers the extended bolus; choosing it composes again from the pump and shows the split for
    /// review, with nothing sent; Deliver on that sends exactly it.
    @Test func anExtendedBolusIsReviewedTwiceThenSent() async throws {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        let dose = try #require(await review(flow, phone, model, units: "2"))
        #expect(dose.request.shape == .now(units: 2))
        let offer = try #require(flow.extendedOffer)
        #expect(offer.initialChoice == .initial)

        await phone.driving(model) { await flow.deliver(extended: .initial) }
        guard case .review(let split) = flow.phase else {
            Issue.record("expected the extended dose for review, got \(flow.phase)")
            return
        }
        #expect(split.request.shape == .extended(nowUnits: 1, laterUnits: 1, duration: 7200))
        #expect(flow.extendedChoice == .initial)
        #expect(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).isEmpty, "nothing sent yet")

        await phone.driving(model) { await flow.deliver(extended: .initial) }
        let sent = try #require(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).last)
        #expect(sent.cargo[8] & 4 != 0)
        #expect(phone.mock.pump.activeExtended != nil)
        await model.shutdown()
    }

    /// During an extended bolus's later part the phone boluses again, as Tandem's Mobi app does: the review says
    /// the bolus goes alongside and offers no second extended bolus, the dashboard lists both to cancel, each by
    /// its own bolus ID, and a cancel naming one leaves the other running.
    @Test func aBolusGoesAlongsideTheLaterPartAndEachIsCancelledByName() async throws {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "2"))
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        #expect(phone.mock.pump.activeExtended != nil)
        #expect(model.extendedBolusRunning)
        // Past the now part: the later part runs alone, and a bolus all now may go.
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(model.bolusBlock == nil)
        #expect(model.cancellableBoluses.count == 1)

        let next = BolusFlow(model: model)
        let dose = try #require(await review(next, phone, model, units: "1.5"))
        #expect(next.extendedOffer == nil)
        #expect(next.alongsideExtended)
        #expect(dose.request.shape == .now(units: 1.5))
        await phone.driving(model) { await next.deliver() }
        #expect(phone.mock.pump.activeBolus != nil && phone.mock.pump.activeExtended != nil)

        let boluses = model.cancellableBoluses
        #expect(boluses.count == 2)
        let extended = try #require(boluses.first { if case .extended = $0.shape { true } else { false } })
        let allNow = try #require(boluses.first { $0.shape == .now(units: 1.5) })
        #expect(extended.cancelLabel == "Cancel the extended bolus (1.00 U over 2 h)")
        #expect(allNow.cancelLabel == "Cancel the 1.50 U bolus")

        #expect(await model.cancelBolus(bolusId: extended.bolusId) == .cancelled)
        #expect(phone.mock.pump.activeExtended == nil)
        #expect(phone.mock.pump.activeBolus?.id == allNow.bolusId)
        await phone.run(model, for: 30, step: 1)
        await model.refreshBolusBlock()
        #expect(model.cancellableBoluses.map(\.bolusId) == [allNow.bolusId])
        #expect(!model.extendedBolusRunning)
        await model.shutdown()
    }

    /// A bolus all now that finished during the later part leaves the extended bolus running: no block, and the
    /// latest outcome is the finished one, but Cancel stays offered for the later part.
    @Test func theLaterPartKeepsItsCancelAfterABolusAlongsideEnds() async throws {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "2"))
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        let next = BolusFlow(model: model)
        _ = try #require(await review(next, phone, model, units: "0.5"))
        await phone.driving(model) { await next.deliver() }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 500) + 30, step: 1)
        await model.refreshBolusBlock()
        #expect(model.latestOutcome?.outcome == .delivered(units: 0.5))
        #expect(model.bolusBlock == nil)
        #expect(phone.mock.pump.activeExtended != nil)
        #expect(model.cancellableBoluses.count == 1)
        #expect(model.offersBolusCancel)
        // Nothing is erased while it runs, the pairing least of all: only the app can stop it.
        if case .refused = await model.fullReset() {} else { Issue.record("a reset must be refused") }
        #expect(model.pairing != nil)
        await model.shutdown()
    }

    /// A t:slim's review offers none, and an extended choice can't reach it.
    @Test func aTslimsReviewOffersNoExtendedBolus() async throws {
        let (phone, model) = await connected(.tslimX2())
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "2"))
        #expect(flow.extendedOffer == nil)
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        guard case .refused(let text) = flow.phase else {
            Issue.record("expected a refusal, got \(flow.phase)")
            return
        }
        #expect(text == DoseRefusal.extendedBolus(.notOffered).userMessage)
        #expect(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        await model.shutdown()
    }

    /// An unknown outcome the Mobi's records can't settle blocks; the review reads the pump's last bolus and IOB
    /// just now, and clearing beside it lets the user bolus again. A review left open past its freshness
    /// doesn't clear.
    @Test func anUnknownOutcomeIsClearedInTheAppBesideAFreshRead() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "1"))
        await phone.driving(model) { await flow.deliver() }
        await phone.run(model, for: 5 * 60, step: 5)
        await model.refreshBolusBlock()
        guard case .unknownOutcome? = model.bolusBlock else {
            Issue.record("expected the unknown-outcome block, got \(String(describing: model.bolusBlock))")
            return
        }
        let stale = try #require(await model.reviewUnknownOutcomes())
        #expect(stale.outcomes.count == 1)
        #expect(stale.pump.insulinOnBoardUnits >= 0)
        await phone.run(model, for: PumpRecordsReview.usableFor + 10, step: 5)
        #expect(!(await model.clearUnknownOutcomesInApp(stale)))
        #expect(model.bolusBlock != nil)

        let fresh = try #require(await model.reviewUnknownOutcomes())
        #expect(await model.clearUnknownOutcomesInApp(fresh))
        #expect(model.bolusBlock == nil)
        await model.shutdown()
    }

    /// Relaunched while an extended bolus's later part runs: nothing in memory says a bolus was sent and the
    /// bolus status doesn't name it, but the ledger's unknown outcome keeps Cancel offered, and the review
    /// can't clear it while the pump names it running.
    @Test func aLaterPartRunningAfterARelaunchCanBeCancelledNotCleared() async throws {
        let (phone, model) = await connected(.mobi())
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "4"))
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        #expect(phone.mock.pump.activeExtended != nil)
        await model.shutdown()

        // The app stopped with the bolus delivering: on launch it is unknown, and the pump still runs it.
        phone.mock.clock.advance(by: 5 * 60)
        let relaunched = await phone.launch()
        _ = await phone.until(relaunched) { relaunched.pump.link == .connected }
        await phone.run(relaunched, for: 30)
        #expect(phone.mock.pump.activeExtended != nil)
        #expect(relaunched.latestOutcome == nil)
        #expect(relaunched.offersBolusCancel)
        let review = try #require(await relaunched.reviewUnknownOutcomes())
        #expect(review.stillRunning)
        #expect(!(await relaunched.clearUnknownOutcomesInApp(review)))
        guard case .unknownOutcome? = relaunched.bolusBlock else {
            Issue.record("expected the block to stay, got \(String(describing: relaunched.bolusBlock))")
            return
        }
        // Cancel stops the later part.
        await phone.driving(relaunched) { _ = await relaunched.cancelBolus() }
        #expect(phone.mock.pump.activeExtended == nil)
        await relaunched.shutdown()
    }

    /// On a pump with no screen a bolus record that can't be read may hide a bolus still running: Cancel is
    /// offered. A t:slim's isn't, as before.
    @Test func anUnreadableRecordOffersCancelOnlyForAPumpWithNoScreen() async throws {
        for profile in [ScriptedPump.Profile.mobi(), .tslimX2()] {
            let phone = Phone(profile: profile)
            phone.mock.deliversToMobi = true
            try Data("unreadable".utf8).write(to: phone.directory.appendingPathComponent("bolus-ledger.json"))
            let model = await phone.launch()
            _ = await phone.until(model) { model.pump.link == .connected }
            #expect(model.bolusBlock == .ledgerUnreadable)
            #expect(model.offersBolusCancel == profile.isMobi)
            await model.shutdown()
        }
    }

    /// A t:slim offers Cancel only for a bolus it can see going, as before.
    @Test func aTslimOffersCancelOnlyForABolusGoing() async throws {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersBolusCancel)
        phone.mock.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "1"))
        await phone.driving(model) { await flow.deliver() }
        await phone.run(model, for: 60, step: 5)
        await model.refreshBolusBlock()
        #expect(!model.offersBolusCancel)
        await model.shutdown()
    }

    /// A t:slim's unknown outcome is confirmed on the pump, never cleared in the app.
    @Test func aTslimsUnknownOutcomeIsntReviewedInTheApp() async throws {
        let (phone, model) = await connected(.tslimX2())
        phone.mock.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        let flow = BolusFlow(model: model)
        _ = try #require(await review(flow, phone, model, units: "1"))
        await phone.driving(model) { await flow.deliver() }
        await phone.run(model, for: 60, step: 5)
        #expect(await model.reviewUnknownOutcomes() == nil)
        await model.shutdown()
    }
}
