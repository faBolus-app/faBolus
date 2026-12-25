import Foundation
import PumpScript
import PumpSession
import RemoteProtocol
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp
@testable import RemoteClient
@testable import WatchContent

/// The watch's screens, tapped through against the phone's real model and the scripted pump.
@MainActor
@Suite(.serialized) struct FlowLoopTests {
    /// Both questions a carb bolus can raise, answered on the watch, give the dose it showed and no other.
    @Test(arguments: [true, false]) func aCorrectedCarbBolus(yes: Bool) async throws {
        let loop = await WatchLoop { $0.glucose = (190, 1) }
        let flow = loop.useFlow()
        flow.pressStart()
        for _ in 0..<6 { flow.stepAmount(up: true) }
        #expect(await loop.until { loop.watch.draft?.question(loop.watch.facts) != nil })
        flow.goOn()
        let asked = try #require(flow.asked)
        let shown = try #require(WatchWords.answers(asked, loop.watch.facts).first { $0.yes == yes })
        flow.answer(yes: yes)
        #expect(flow.step == .confirm)
        loop.confirmInFlow()
        #expect(flow.step == nil && flow.button.cancel != nil)
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivering) })
        #expect(loop.initiated == 1)
        #expect(loop.watch.sent?.requestedMilliunits.map(WatchWords.units) == shown.dose)
        #expect(loop.mock.pump.activeBolus != nil)
        flow.pressCancel()
        #expect(await loop.until { loop.mock.pump.activeBolus == nil })
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.stopped) })
        #expect(WatchWords.line(loop.watch)?.text.hasPrefix("Stopped") == true)
        await loop.model.shutdown()
    }

    /// The phone asks about low insulin: its question comes up on the watch, and only 1, 2, 3 again sends the dose.
    @Test func thePhonesQuestionComesUp() async {
        let loop = await WatchLoop { $0.reservoirUnits = 1 }
        let flow = loop.useFlow()
        loop.arm(units: 500)
        flow.pressStart()
        flow.toggleMode()
        for _ in 0..<10 { flow.stepAmount(up: true) }
        flow.goOn()
        loop.confirmInFlow()
        #expect(await loop.until { flow.showsRequest })
        #expect(flow.offersGoOn && loop.initiated == 0)
        flow.confirmAgain()
        await loop.run(2)
        #expect(loop.initiated == 0)
        loop.confirmInFlow()
        #expect(await loop.until { loop.watch.sent?.stage == .phone(.delivering) })
        #expect(loop.initiated == 1)
        await loop.model.shutdown()
    }

    private func mobi() async -> (WatchLoop, WatchFlow) {
        let loop = await WatchLoop(profile: .mobi())
        let flow = loop.useFlow()
        // A Mobi's link has to have held for 20 s before a delivery's commands go out.
        await loop.run(25)
        #expect(await loop.until { loop.watch.startBlock == nil })
        return (loop, flow)
    }

    private func enter(_ milliunits: Int, _ flow: WatchFlow) {
        flow.pressStart()
        flow.toggleMode()
        for _ in 0..<(milliunits / 50) { flow.stepAmount(up: true) }
        flow.goOn()
    }

    /// The split chosen on the watch is the one the Mobi runs.
    @Test func anExtendedBolusOnAMobi() async throws {
        let (loop, flow) = await mobi()
        enter(2000, flow)
        flow.openExtend()
        let choice: ExtendedBolus.Choice = try #require(flow.extendStart)
        flow.extend(choice)
        loop.confirmInFlow()
        #expect(await loop.until { loop.mock.pump.activeExtended != nil })
        let sent = try #require(loop.mock.pump.arrivals(of: InitiateBolusRequest.self).last)
        #expect(sent.cargo[8] & 4 != 0, "an extended InitiateBolus")
        #expect(
            await loop.until {
                loop.watch.status?.payload.activeBolus?.extended?.durationSeconds == Int(choice.duration)
            })
        await loop.model.shutdown()
    }

    /// An outcome nobody knows: it comes up on the watch, blocks the next bolus, and is reviewed and cleared there by the
    /// phone's own rules.
    @Test func anUnknownOutcomeOnAMobi() async {
        let (loop, flow) = await mobi()
        loop.mock.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        enter(2000, flow)
        loop.confirmInFlow()
        #expect(await loop.until(300) { flow.showsRequest && loop.watch.sent?.stage == .phone(.unknown) })
        flow.closeRequest()
        #expect(await loop.until { flow.button.start == .review })
        #expect(flow.button.isSplit, "Cancel stays beside it")
        flow.pressStart()
        #expect(await loop.until { flow.reviewButton == .clear })
        flow.pressReview()
        #expect(await loop.until { loop.watch.review?.stage == .answered(.cleared) })
        #expect(loop.model.bolusBlock == nil)
        flow.closeReview()
        #expect(await loop.until { flow.button.start == .bolus })
        await loop.model.shutdown()
    }
}
