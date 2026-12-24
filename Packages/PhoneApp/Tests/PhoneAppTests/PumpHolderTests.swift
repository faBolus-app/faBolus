import Foundation
import PumpSession
import TandemBLE
import TandemLink
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Pebble that can hold the pump. The test says what it holds and how it answers.
@MainActor
private final class HoldingWatch: WatchHeldPump {
    let happenings: AsyncStream<PumpLinkEvent>
    private let sink: AsyncStream<PumpLinkEvent>.Continuation
    var phase = LinkPhase.idle
    var now: LinkTime = 0
    var support = SupportMatrix()
    var sittingOut: Set<MessageKey> = []
    var clockReading: (pumpTime: UInt32, receivedAt: LinkTime)?
    var identity: TandemLink.PumpIdentity?
    var lastIdentity: TandemLink.PumpIdentity?
    var holdWindow: Double = 10
    var answer = LetGoAnswer.noAnswer
    var recordID: UInt32?

    init() {
        var sink: AsyncStream<PumpLinkEvent>.Continuation!
        happenings = AsyncStream { sink = $0 }
        self.sink = sink
    }
    func says(_ holding: WatchHolding?) { sink.yield(.watchHolds(holding)) }
    func connect(to target: PumpTarget, support: SupportMatrix) {}
    func scanForPairing() {}
    func stop() {}
    func setAppActive(_ active: Bool) {}
    func retest(_ key: MessageKey) {}
    func pairingStep(of peripheralID: UUID) -> PumpPairingStep? { nil }
    func send(_ message: any Message, allowing: OperationRisk, deadline: Double) async -> RequestResult {
        .notSent(.notReady)
    }
    func letGo() async -> LetGoAnswer { answer }
    func answer(_ id: UInt32, _ answer: LetGoAnswer, lastBolus: GivenBolus?) {}
    func give(
        _ dose: ComposedDose, name: String, confirmedAgo: TimeInterval, insulinReadAgo: TimeInterval?
    ) async -> WatchDecision { .notSent }
    func cancel(_ which: WatchedCancel) async -> (result: CancelResult, bolusId: Int?) { (.notConnected, nil) }
    func askAbout(_ name: String) {}
}

/// Giving the pump to the Pebble and taking it back, as the app shows it.
@MainActor
@Suite struct PumpHolderTests {
    private static let held = WatchHolding(model: .tslimX2, serial: 1693, link: .ready)

    @Test func thePumpIsGivenAndTakenBack() async throws {
        let phone = Phone()
        let watch = HoldingWatch()
        let model = await phone.launch(adjust: { $0.makeWatchedPump = { watch } })
        #expect(await phone.until(model) { model.pump.link == .connected })
        #expect(!model.offersGivingToWatch, "no watch has said that it can")
        watch.says(nil)
        await phone.settle(model)
        #expect(model.offersGivingToWatch && model.pumpHolder == .phone && model.showsBolusTab)

        #expect(await model.giveToWatch() == nil)
        await phone.settle(model)
        #expect(model.pumpHolder == .watch(nil) && model.watchHasPump && !model.offersGivingToWatch)
        #expect(!model.showsBolusTab && model.pairing?.scheme == .watch && model.pump.link == .disconnected)
        watch.says(Self.held)
        await phone.settle(model)
        #expect(model.pumpHolder == .watch(Self.held))

        // Launched again, it's the watch's still.
        let again = await phone.launch(adjust: { $0.makeWatchedPump = { watch } })
        #expect(again.watchHasPump && !again.showsBolusTab)

        watch.answer = .keptForBolus
        guard case .kept(let why)? = await model.takeFromWatch() else {
            Issue.record("it was kept")
            return
        }
        #expect(why.hasPrefix("The watch keeps the pump"))
        watch.answer = .noAnswer
        #expect(await model.takeFromWatch() == .noAnswer)
        #expect(model.watchHasPump)
        #expect(await model.takeFromWatch(withoutAnswer: true) == nil)
        await phone.settle(model)
        #expect(model.pumpHolder == .phone && model.pairing == nil && !model.offersGivingToWatch)
    }

    @Test func withTwoInChargeTheBolusTabGoes() async {
        let phone = Phone()
        let watch = HoldingWatch()
        let model = await phone.launch(adjust: { $0.makeWatchedPump = { watch } })
        #expect(await phone.until(model) { model.pump.link == .connected })
        watch.says(WatchHolding(model: .tslimX2, serial: 1693, link: .away))
        await phone.settle(model)
        #expect(!model.showsBolusTab && model.watchHasPump && model.pump.link == .connected)
        #expect(model.offersGivingToWatch, "it may stay with the watch")
        watch.says(nil)
        await phone.settle(model)
        #expect(model.showsBolusTab && !model.watchHasPump)
        watch.says(Self.held)
        await phone.settle(model)
        #expect(await model.giveToWatch() == nil)
        await phone.settle(model)
        #expect(model.pumpHolder == .watch(Self.held) && !model.offersGivingToWatch && model.pairing?.scheme == .watch)
    }
}
