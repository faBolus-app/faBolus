import Foundation
import PumpScript
import PumpSession
import RemoteProtocol
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The watch on the scripted Mobi, under a test-only support that delivers to it, through the real host,
/// composer, ledger and session: an extended bolus the watch confirmed goes to the pump as one, and an unknown
/// outcome is reviewed and cleared from the watch by the phone's own rules.
@MainActor
@Suite struct MobiWatchBolusAppTests {
    private func connected() async -> (Phone, AppModel) {
        let phone = Phone(profile: .mobi())
        phone.mock.deliversToMobi = true
        let model = await phone.launch()
        model.settings.garminBolusEnabled = true
        await model.settingsChanged()
        phone.watch.connect()
        _ = await phone.until(model) { model.pump.link == .connected }
        // The link has held (a Mobi's hold is 20 s), so the delivery's untested commands may go out.
        await phone.run(model, for: 25)
        return (phone, model)
    }

    private func bolus(_ id: String, _ model: AppModel, extended: ExtendedRequest? = nil) -> RemoteMessage {
        .bolus(
            BolusRequestPayload(
                requestId: id, sentAt: Int(model.now.timeIntervalSince1970) - 2, amount: .units(milliunits: 2000),
                glucoseMgdl: nil, includeStaleGlucose: false, extended: extended))
    }

    private func outcomes(_ phone: Phone, _ id: String) -> [BolusOutcomePayload] {
        phone.watch.sent.compactMap { if case .bolusOutcome(let p) = $0, p.requestId == id { p } else { nil } }
    }

    @Test func theWatchsExtendedBolusGoesToTheMobiAsOne() async throws {
        let (phone, model) = await connected()
        #expect(model.display.capabilities.offersRemoteBolus)
        let split = ExtendedRequest(nowPercent: 50, durationSeconds: 7200, nowMilliunits: 1000, laterMilliunits: 1000)
        await phone.driving(model) {
            phone.watch.receive(bolus("w-ext", model, extended: split))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        let sent = try #require(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).last)
        #expect(sent.cargo[8] & 4 != 0, "an extended InitiateBolus")
        #expect(phone.mock.pump.activeExtended != nil)
        #expect(outcomes(phone, "w-ext").contains { $0.outcome == .delivering || $0.outcome == .accepted })
        // The status shows it going, with its later part, so the watch keeps its Cancel.
        let status = phone.watch.sent.compactMap { if case .status(let s) = $0 { s } else { nil } }.last
        #expect(status?.activeBolus?.extended == ExtendedPart(laterMilliunits: 1000, durationSeconds: 7200))
        await model.shutdown()
    }

    @Test func aSplitTheWatchShowedWronglyIsntSent() async throws {
        let (phone, model) = await connected()
        let wrong = ExtendedRequest(nowPercent: 50, durationSeconds: 7200, nowMilliunits: 1500, laterMilliunits: 500)
        await phone.driving(model) {
            phone.watch.receive(bolus("w-wrong", model, extended: wrong))
            await phone.settle(model)
        }
        await phone.run(model, for: 5)
        #expect(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        let last = try #require(outcomes(phone, "w-wrong").last)
        #expect(last.outcome == .failed)
        #expect(last.message?.contains("1.00 U now") == true)
        await model.shutdown()
    }

    @Test func anUnknownOutcomeIsReviewedAndClearedFromTheWatch() async throws {
        let (phone, model) = await connected()
        phone.mock.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        await phone.driving(model) {
            phone.watch.receive(bolus("w-lost", model))
            await phone.settle(model)
        }
        await phone.run(model, for: 5 * 60, step: 5)
        await model.refreshBolusBlock()
        guard case .unknownOutcome? = model.bolusBlock else {
            Issue.record("expected the unknown-outcome block, got \(String(describing: model.bolusBlock))")
            return
        }
        let status = phone.watch.sent.compactMap { if case .status(let s) = $0 { s } else { nil } }.last
        #expect(status?.bolusBlock == .outcomeUnknown && status?.unknownReviewable == true)
        // The watch's words for it point back to faBolus, never to a pump screen.
        #expect(outcomes(phone, "w-lost").last?.message == PumpWording(.mobi).unknownOutcomeOnRemote)

        await phone.driving(model) {
            phone.watch.receive(.reviewUnknown(ReviewUnknownPayload(requestId: "r-1")))
            await phone.settle(model)
        }
        let review = phone.watch.sent.compactMap { if case .unknownReview(let p) = $0 { p } else { nil } }.last
        guard case .review(let shown)? = review?.answer else {
            Issue.record("no review: \(String(describing: review))")
            return
        }
        #expect(shown.outcomes.map(\.requestedMilliunits) == [2000])

        await phone.driving(model) {
            phone.watch.receive(.clearUnknown(ClearUnknownPayload(requestId: "c-1", reviewId: "r-1")))
            await phone.settle(model)
        }
        let cleared = phone.watch.sent.compactMap { if case .clearUnknownResult(let p) = $0 { p } else { nil } }.last
        #expect(cleared?.result == .cleared)
        #expect(model.bolusBlock == nil)
        await model.shutdown()
    }
}
