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
