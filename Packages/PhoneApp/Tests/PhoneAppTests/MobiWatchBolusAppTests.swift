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
        // A watch app that handles a pump with no screen says so.
        phone.watch.receive(poll(model, handlesNoScreenPump: true))
        await phone.settle(model)
        return (phone, model)
    }

    private func bolus(
        _ id: String, _ model: AppModel, milliunits: Int = 2000, extended: ExtendedRequest? = nil,
        handlesNoScreenPump: Bool = true
    ) -> RemoteMessage {
        .bolus(
            BolusRequestPayload(
                requestId: id, sentAt: Int(model.now.timeIntervalSince1970) - 2, amount: .units(milliunits: milliunits),
                glucoseMgdl: nil, includeStaleGlucose: false, extended: extended, noScreenPump: handlesNoScreenPump))
    }

    private func poll(_ model: AppModel, handlesNoScreenPump: Bool) -> RemoteMessage {
        .poll(
            PollPayload(
                configRevision: nil, awaitingRequestId: nil, wantsHistory: false, freshGlucose: false,
                appVersion: "test", noScreenPump: handlesNoScreenPump))
    }

    private func lastStatus(_ phone: Phone) -> StatusPayload? {
        phone.watch.sent.compactMap { if case .status(let s) = $0 { s } else { nil } }.last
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

    /// Once the extended bolus's now part has ended the watch may bolus again, as the phone may: the status lets
    /// a bolus all now start, offers no second extended bolus, and keeps the later part going with its Cancel. A
    /// watch Cancel then stops the bolus all now first, and a second one the later part.
    @Test func theWatchBolusesBesideTheLaterPartAndCancelsEachInTurn() async throws {
        let (phone, model) = await connected()
        let split = ExtendedRequest(nowPercent: 50, durationSeconds: 7200, nowMilliunits: 1000, laterMilliunits: 1000)
        await phone.driving(model) {
            phone.watch.receive(bolus("w-ext", model, extended: split))
            await phone.settle(model)
        }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        await model.refreshBolusBlock()
        #expect(model.bolusBlock == nil && model.extendedBolusRunning)
        let alone = try #require(lastStatus(phone))
        #expect(alone.bolusBlock == nil, "a bolus all now may start beside the later part")
        #expect(alone.extendedOffer == nil, "no second extended bolus")
        #expect(alone.activeBolus?.extended == ExtendedPart(laterMilliunits: 1000, durationSeconds: 7200))

        await phone.driving(model) {
            phone.watch.receive(bolus("w-now", model, milliunits: 500))
            await phone.settle(model)
        }
        await phone.run(model, for: 5)
        #expect(phone.mock.pump.activeBolus != nil && phone.mock.pump.activeExtended != nil)
        let beside = try #require(lastStatus(phone))
        #expect(beside.activeBolus?.requestedMilliunits == 500 && beside.activeBolus?.extended == nil)
        #expect(beside.laterPart?.laterMilliunits == 1000)

        await phone.driving(model) {
            phone.watch.receive(.cancel(CancelPayload(requestId: "x-1", bolusRequestId: "w-now")))
            await phone.settle(model)
        }
        await phone.run(model, for: 5)
        #expect(phone.mock.pump.activeBolus == nil, "the bolus all now first")
        #expect(phone.mock.pump.activeExtended != nil, "the later part goes on")
        await phone.driving(model) {
            phone.watch.receive(.cancel(CancelPayload(requestId: "x-2", bolusRequestId: "w-ext")))
            await phone.settle(model)
        }
        await phone.run(model, for: 5)
        #expect(phone.mock.pump.activeExtended == nil)
        await model.shutdown()
    }

    /// A watch Cancel that arrives while its bolus all now is still being composed beside a later part stops
    /// that bolus before it is sent and leaves the later part running: the pump is asked nothing.
    @Test func aCancelDuringComposeBesideALaterPartLeavesTheLaterPart() async throws {
        let (phone, model) = await connected()
        let split = ExtendedRequest(nowPercent: 50, durationSeconds: 7200, nowMilliunits: 1000, laterMilliunits: 1000)
        await phone.driving(model) {
            phone.watch.receive(bolus("w-ext", model, extended: split))
            await phone.settle(model)
        }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(phone.mock.pump.activeExtended != nil)

        await phone.driving(model) {
            // The cancel reaches the host before the compose has read the pump.
            phone.watch.receive(bolus("w-now", model, milliunits: 500))
            phone.watch.receive(.cancel(CancelPayload(requestId: "x-1", bolusRequestId: "w-now")))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(outcomes(phone, "w-now").last?.outcome == .failed)
        #expect(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).count == 1, "only the extended bolus")
        #expect(phone.mock.pump.activeExtended != nil, "the later part goes on")
        await model.shutdown()
    }

    /// An older watch app, which doesn't say it handles a pump with no screen, is shown the Mobi as bolused from
    /// the phone only, and its request is refused with those words: nothing goes to the pump.
    @Test func anOlderWatchAppCantBolusAMobi() async throws {
        let (phone, model) = await connected()
        await phone.driving(model) {
            phone.watch.receive(poll(model, handlesNoScreenPump: false))
            await phone.settle(model)
        }
        await phone.run(model, for: 2)
        #expect(lastStatus(phone)?.bolusBlock == .remoteBolusNotOffered)
        await phone.driving(model) {
            phone.watch.receive(bolus("w-old", model, handlesNoScreenPump: false))
            await phone.settle(model)
        }
        await phone.run(model, for: 5)
        #expect(outcomes(phone, "w-old").last?.outcome == .failed)
        #expect(phone.mock.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        await model.shutdown()
    }

    /// Relaunched while the watch's extended bolus runs: its outcome is unknown, but it may still be running, so a
    /// cancel for a new request still being composed asks the pump nothing and the later part goes on.
    @Test func afterARelaunchACancelDuringComposeLeavesTheLaterPart() async throws {
        let (phone, model) = await connected()
        let split = ExtendedRequest(nowPercent: 50, durationSeconds: 7200, nowMilliunits: 1000, laterMilliunits: 1000)
        await phone.driving(model) {
            phone.watch.receive(bolus("w-ext", model, extended: split))
            await phone.settle(model)
        }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(phone.mock.pump.activeExtended != nil)
        await model.shutdown()

        phone.mock.clock.advance(by: 60)
        let relaunched = await phone.launch()
        relaunched.settings.garminBolusEnabled = true
        await relaunched.settingsChanged()
        phone.watch.connect()
        _ = await phone.until(relaunched) { relaunched.pump.link == .connected }
        await phone.run(relaunched, for: 25)
        phone.watch.receive(poll(relaunched, handlesNoScreenPump: true))
        await phone.settle(relaunched)
        await relaunched.refreshBolusBlock()
        guard case .unknownOutcome? = relaunched.bolusBlock else {
            Issue.record("expected the unknown outcome, got \(String(describing: relaunched.bolusBlock))")
            return
        }
        await phone.driving(relaunched) {
            phone.watch.receive(bolus("w-now", relaunched, milliunits: 500))
            phone.watch.receive(.cancel(CancelPayload(requestId: "x-1", bolusRequestId: "w-now")))
            await phone.settle(relaunched)
        }
        await phone.run(relaunched, for: 10)
        #expect(phone.mock.pump.activeExtended != nil, "the later part goes on")
        await relaunched.shutdown()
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
