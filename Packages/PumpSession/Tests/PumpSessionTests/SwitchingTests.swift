import Foundation
import PumpScript
import TandemBLE
import TandemLink
import TandemMessages
import Testing
import faBolusCore

@testable import PumpSession

/// The watch, as the session hears of it. The test says what it holds and how it answers.
@MainActor
private final class FakeWatch: WatchHeldPump {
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
    /// The session goes by the watch.
    var isListenedTo = false
    var answers: [LetGoAnswer] = []
    var asked = 0
    var said: [UInt32: LetGoAnswer] = [:]
    var saidBolus: GivenBolus?
    var recordID: UInt32?
    /// Tried to send.
    var sent: [String] = []

    init() {
        var sink: AsyncStream<PumpLinkEvent>.Continuation!
        happenings = AsyncStream { sink = $0 }
        self.sink = sink
    }

    func connect(to target: PumpTarget, support: SupportMatrix) { isListenedTo = true }
    func scanForPairing() {}
    func stop() { isListenedTo = false }
    func setAppActive(_ active: Bool) {}
    func retest(_ key: MessageKey) {}
    func pairingStep(of peripheralID: UUID) -> PumpPairingStep? { nil }
    func send(_ message: any Message, allowing: OperationRisk, deadline: Double) async -> RequestResult {
        sent.append("\(type(of: message))")
        return .notSent(.notReady)
    }
    func letGo() async -> LetGoAnswer {
        asked += 1
        return answers.isEmpty ? .noAnswer : answers.removeFirst()
    }
    func answer(_ id: UInt32, _ answer: LetGoAnswer, lastBolus: GivenBolus?) {
        said[id] = answer
        saidBolus = lastBolus
    }
    var decisions: [WatchDecision] = []
    var given: [(name: String, dose: ComposedDose)] = []
    /// It takes its time over a bolus, until the test answers for it.
    var waits = false
    var decision: CheckedContinuation<WatchDecision, Never>?
    var cancels: [WatchedCancel] = []
    var askedAbout: [String] = []
    var cancelEnds: (result: CancelResult, bolusId: Int?) = (.cancelled, 7)
    func give(
        _ dose: ComposedDose, name: String, confirmedAgo: TimeInterval, insulinReadAgo: TimeInterval?
    ) async -> WatchDecision {
        given.append((name, dose))
        if waits { return await withCheckedContinuation { decision = $0 } }
        return decisions.isEmpty ? .taken : decisions.removeFirst()
    }
    func cancel(_ which: WatchedCancel) async -> (result: CancelResult, bolusId: Int?) {
        cancels.append(which)
        return cancelEnds
    }
    func askAbout(_ name: String) { askedAbout.append(name) }

    func says(_ event: PumpLinkEvent) { sink.yield(event) }
    static func holding(
        _ link: WatchHolding.Link = .ready, serial: UInt32? = 1693, model: faBolusCore.PumpModel = .tslimX2
    ) -> PumpLinkEvent { .watchHolds(WatchHolding(model: model, serial: serial, link: link)) }
}

/// The pump between this phone and the watch.
@MainActor
@Suite struct SwitchingTests {
    private func rigs(
        _ model: TestPump = .tslim, paired: Bool = true, record: PumpSessionRecord? = nil,
        configure: (ScriptedPump) -> Void = { _ in }
    ) async -> (Rig, FakeWatch) {
        let watch = FakeWatch()
        let rig = Rig(model: model, paired: paired, record: record, configure: configure, watch: { _ in watch })
        if paired, record == nil { await rig.startHeld() } else { await rig.start() }
        return (rig, watch)
    }

    private func says(_ watch: FakeWatch, _ event: PumpLinkEvent, _ rig: Rig) async {
        watch.says(event)
        for _ in 0..<50 { await Task.yield() }
        await rig.settle()
    }

    private static let watched = StoredPairing(
        peripheralID: StoredPairing.watchedPumpID, model: .tslimX2, scheme: .watch, advertisedName: nil,
        trustedSerial: 1693, pairedAt: Date(timeIntervalSince1970: 1_700_000_000))

    @Test(arguments: TestPump.allCases) func thePumpIsGivenAway(model: TestPump) async throws {
        let (rig, watch) = await rigs(model)
        let session = rig.session
        #expect(await session.state.capabilities.canDeliverBolus)
        let given = await rig.run(upTo: 15) { await session.giveToWatch() }
        #expect(given == .letGo && !rig.pump.linked)
        #expect(rig.pump.toldToUnpair == (model == .mobi))
        #expect(await session.isWatchLed)
        #expect(watch.isListenedTo)
        let pairing = try #require(rig.store.load()?.pairing)
        #expect(pairing.scheme == .watch && pairing.trustedSerial == 1693 && pairing.model == model.model)
        #expect(rig.secrets.secret(for: PairingSecrets.account) == nil, "nothing is left to sign with")
        // It can't dose or change anything, and doesn't look for the pump by itself.
        #expect(await !session.state.capabilities.canDeliverBolus)
        #expect(await session.state.capabilities.managementActions.isEmpty)
        #expect(await session.deliver(composed(1)) == .notStarted(.notConnected))
        rig.connection.setAppActive(false)
        rig.connection.setAppActive(true)
        await rig.run(for: 60, step: 5)
        #expect(!rig.pump.linked && rig.pump.arrivals.allSatisfy { $0.opCode != 158 })
        // Asked again, as when the answer was lost.
        #expect(await session.giveToWatch() == .letGo)
        await says(watch, .watchWantsPump(5), rig)
        #expect(watch.said == [5: .letGo])
    }

    @Test func theWatchMayAskForIt() async {
        let (rig, watch) = await rigs()
        await says(watch, .watchWantsPump(9), rig)
        #expect(watch.said == [9: .letGo])
        #expect(await rig.session.isWatchLed)
        #expect(!rig.pump.linked)
    }

    @Test func aBolusKeepsThePumpHere() async {
        let (rig, watch) = await rigs()
        let session = rig.session
        let started = await rig.run(upTo: 20) { await session.deliver(composed(5)) }
        #expect(started != nil)
        #expect(await rig.run(upTo: 20) { await session.giveToWatch() } == .keptForBolus)
        await says(watch, .watchWantsPump(1), rig)
        #expect(watch.said == [1: .keptForBolus] && rig.pump.linked)
        #expect(await !session.isWatchLed)
        #expect(rig.secrets.secret(for: PairingSecrets.account) != nil)
    }

    @Test func anUnknownOutcomeKeepsThePumpHere() async {
        let (rig, _) = await rigs()
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        guard case .started(_, .unknown) = await rig.run(upTo: 60, finishing: { await session.deliver(composed(1)) })
        else {
            Issue.record("expected an unknown outcome")
            return
        }
        #expect(await rig.run(upTo: 20) { await session.giveToWatch() } == .keptForUnknownBolus)
        #expect(await !session.isWatchLed)
        #expect(await session.pairing?.scheme == .legacy)
    }

    @Test func theWatchGivesItBack() async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        let session = rig.session
        await says(watch, FakeWatch.holding(), rig)
        #expect(await session.holder == .watch(WatchHolding(model: .tslimX2, serial: 1693, link: .ready)))
        // Never both: this phone doesn't look for a pump, let alone pair, while the watch has it.
        await session.scanForPairing()
        #expect(rig.connection.state.phase == .idle)
        await #expect(throws: PumpSession.PairingRefusal.watchHoldsPump) {
            try await session.pair(
                peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: ScriptedPump.code)
        }
        watch.answers = [.keptForBolus, .noAnswer, .letGo]
        #expect(await session.takeFromWatch() == .keptForBolus)
        #expect(await session.isWatchLed)
        #expect(await session.takeFromWatch() == .noAnswer)
        #expect(await session.isWatchLed)
        #expect(await session.takeFromWatch() == .letGo)
        #expect(await session.pairing == nil)
        #expect(await !session.isWatchLed)
        #expect(await session.holder == .phone)
        #expect(!watch.isListenedTo)
        try await session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: ScriptedPump.code)
        await rig.settle()
        #expect(await session.state.link == .connected)
        #expect(await session.state.capabilities.canDeliverBolus)
        #expect(await session.pairing?.scheme == .legacy)
    }

    /// The user went on without the watch. When it's back, still with a pairing, it's told to let go, and meanwhile
    /// this phone is the one in charge. A watch that can't let go has something to say, so the user chooses again.
    @Test(arguments: [true, false]) func aWatchThatWasntAskedLetsGoLater(agrees: Bool) async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        let session = rig.session
        #expect(await session.takeFromWatch(withoutAnswer: true) == .letGo)
        try await session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: ScriptedPump.code)
        await rig.settle()
        #expect(rig.store.load()?.watchIsToLetGo == true)
        let before = watch.asked
        watch.answers = [.noAnswer, agrees ? .letGo : .keptForBolus]
        await says(watch, FakeWatch.holding(.away), rig)
        #expect(watch.asked == before + 1)
        #expect(await session.holder == .phone)
        await says(watch, FakeWatch.holding(.away), rig)
        #expect(watch.asked == before + 2 && rig.store.load()?.watchIsToLetGo == false)
        #expect(await session.state.capabilities.canDeliverBolus == agrees)
        #expect(await (session.holder == .phone) == agrees)
    }

    /// It was paired again since, with this phone away: connected to the pump, its pairing is the later one.
    @Test func aWatchThatPairedAgainIsntAsked() async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        let session = rig.session
        #expect(await session.takeFromWatch(withoutAnswer: true) == .letGo)
        try await session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: ScriptedPump.code)
        await rig.settle()
        rig.pump.rejectsPairing = true
        rig.transport.drop()
        let before = watch.asked
        await says(watch, FakeWatch.holding(), rig)
        #expect(watch.asked == before && rig.store.load()?.watchIsToLetGo == false)
        #expect(await !session.state.capabilities.canDeliverBolus)
        await rig.run(for: 30, step: 1)
        #expect(await session.isWatchLed, "the pump refused this phone")
    }

    /// The watch says that it has the pump while this phone pairs, which comes to nothing. The app is told all the same.
    @Test(arguments: [true, false]) func aClaimDuringAPairingIsTold(leaves: Bool) async throws {
        let (rig, watch) = await rigs()
        let session = rig.session
        rig.pump.inRange = false
        rig.transport.drop()
        try await session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: ScriptedPump.code)
        await says(watch, FakeWatch.holding(.away), rig)
        let told = { await rig.log.events.filter { $0 == .pumpHolderChanged }.count }
        let before = await told()
        if leaves {
            await session.endPairingScan()
        } else {
            rig.pump.rejectsPairing = true
            rig.transport.pumpComesBack()
            await rig.run(for: 60, step: 1)
        }
        await rig.settle()
        #expect(await told() == before + 1)
        #expect(await session.holder == .both(WatchHolding(model: .tslimX2, serial: 1693, link: .away)))
        #expect(await !session.state.capabilities.canDeliverBolus)
        // Said again, it's nothing new. And it can stay with the watch.
        await says(watch, FakeWatch.holding(.away), rig)
        #expect(await told() == before + 1)
        #expect(await rig.run(upTo: 20) { await session.giveToWatch() } == .letGo)
        #expect(await session.isWatchLed)
    }

    /// The user took the pump from a watch that wasn't there, then gave it to that watch after all: it keeps it.
    @Test func theLastChoiceCounts() async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        let session = rig.session
        #expect(await session.takeFromWatch(withoutAnswer: true) == .letGo)
        try await session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: "tslim X2 ***693", code: ScriptedPump.code)
        await rig.settle()
        #expect(await rig.run(upTo: 20) { await session.giveToWatch() } == .letGo)
        let before = watch.asked
        await says(watch, FakeWatch.holding(), rig)
        #expect(watch.asked == before)
        #expect(await session.holder == .watch(WatchHolding(model: .tslimX2, serial: 1693, link: .ready)))
    }

    /// The watch paired while this phone was away, and the pump took this phone's pairing for its own no more.
    @Test func aPhoneThatWasReplacedFollowsTheWatch() async {
        let (rig, watch) = await rigs()
        let session = rig.session
        rig.pump.rejectsPairing = true
        rig.transport.drop()
        await rig.run(for: 30, step: 1)
        guard case .failed(.authenticationRejected) = rig.connection.state.phase else {
            Issue.record("\(rig.connection.state.phase)")
            return
        }
        #expect(await session.pairing?.scheme == .legacy)
        await says(watch, FakeWatch.holding(), rig)
        #expect(await session.isWatchLed)
        #expect(watch.isListenedTo)
        #expect(await session.pairing?.trustedSerial == 1693)
    }

    @Test func aPhoneThatIsRefusedLaterFollowsToo() async {
        let (rig, watch) = await rigs()
        let session = rig.session
        rig.pump.rejectsPairing = true
        rig.transport.drop()
        await says(watch, FakeWatch.holding(), rig)
        await rig.run(for: 30, step: 1)
        #expect(await session.isWatchLed)
        #expect(watch.isListenedTo)
        #expect(await !rig.log.events.contains(.linkFailed(.pairingRejected)), "there's nothing for the user to do")
    }

    /// Both say that they have it, and nothing has refused this phone: it only shows the pump until the user chooses.
    @Test func withTwoInChargeThisOneOnlyReads() async {
        let (rig, watch) = await rigs()
        let session = rig.session
        await says(watch, FakeWatch.holding(.away), rig)
        #expect(await session.holder == .both(WatchHolding(model: .tslimX2, serial: 1693, link: .away)))
        #expect(await session.state.link == .connected)
        #expect(await !session.state.capabilities.canDeliverBolus)
        #expect(await session.deliver(composed(1)) == .notStarted(.pumpNotTrusted))
        await rig.run(for: 60, step: 5)
        #expect(await session.state.reservoirUnits != nil)
        #expect(await !session.state.capabilities.canDeliverBolus)
        // Its user chose this phone, or the watch let go by itself.
        watch.answers = [.letGo]
        #expect(await session.takeFromWatch() == .letGo)
        #expect(await session.holder == .phone)
        #expect(await session.state.capabilities.canDeliverBolus)
        #expect(await session.state.link == .connected)
        await says(watch, FakeWatch.holding(.away), rig)
        await says(watch, .watchHolds(nil), rig)
        #expect(await session.state.capabilities.canDeliverBolus)
        #expect(
            await session.deliver(composed(1)) == .notStarted(.blocked(.recordsNotRead)), "the watch may have bolused")
        await rig.run(for: 20, step: 1)
        guard case .started = await session.deliver(composed(1)) else {
            Issue.record("it's this phone's again")
            return
        }
    }

    /// The pump refused the watch: this phone paired with it since, and only the watch doesn't know.
    @Test func aWatchThatWasReplacedIsToldToLetGo() async {
        let (rig, watch) = await rigs()
        watch.answers = [.letGo]
        await says(watch, FakeWatch.holding(.refused), rig)
        #expect(watch.asked == 1)
        #expect(await rig.session.holder == .phone)
        #expect(await rig.session.state.capabilities.canDeliverBolus)
    }

    @Test func aPhoneWithNoPumpFollowsTheWatch() async {
        let (rig, watch) = await rigs(paired: false)
        let session = rig.session
        await says(watch, FakeWatch.holding(.away), rig)
        #expect(await session.pairing == nil, "not before the watch has been connected to it")
        await says(watch, FakeWatch.holding(serial: 77), rig)
        #expect(await session.isWatchLed)
        #expect(await session.pairing?.trustedSerial == 77)
        // The watch was paired with another pump since: that's the user's pump now.
        await says(watch, FakeWatch.holding(serial: 78, model: .mobi), rig)
        #expect(await session.pairing?.trustedSerial == 78)
        #expect(await session.pairing?.model == .mobi)
        // The watch passes on what faBolus changes on a Mobi, but the pairing is its own to end.
        let actions = await session.state.capabilities.managementActions
        #expect(actions.contains(.tempBasal) && !actions.contains(.unpairOnPump))
    }

    /// Relaunched, it's as it was: no connection of this phone's own.
    @Test func aRelaunchKeepsToTheWatch() async {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        #expect(await rig.session.isWatchLed)
        #expect(watch.isListenedTo)
        await rig.run(for: 30, step: 5)
        #expect(!rig.pump.linked)
        #expect(!rig.transport.commands.contains { if case .connect = $0 { true } else { false } })
        #expect(await !rig.session.state.capabilities.canDeliverBolus)
    }
    // MARK: The last bolus before the switch

    private func take(_ rig: Rig) async throws {
        #expect(await rig.session.takeFromWatch(withoutAnswer: true) == .letGo)
        try await rig.session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: rig.model.advertisedName, code: rig.model.code)
    }

    /// The watch gave a bolus that this phone never saw. Nothing goes here until the pump's own records have it.
    @Test func aBolusOfTheWatchsIsReadFromThePumpFirst() async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        let session = rig.session
        await says(watch, FakeWatch.holding(), rig)
        await says(watch, .watchGave(GivenBolus(pumpKey: "tandem|1693", bolusId: 10650, pumpClock: 512_442_842)), rig)
        #expect(rig.ledgerStore.saved?.otherGave?.bolusId == 10650, "kept, in case the watch is gone later")
        #expect(await rig.ledger.block == nil, "it's the watch's pump")
        rig.pump.startBolus(id: 10650, milliunits: 1000)
        try await take(rig)
        #expect(rig.ledgerStore.saved?.awaitsPumpRecords == true)
        await rig.run(for: 5, step: 0.5)
        #expect(await session.state.link == .connected)
        #expect(await rig.ledger.block == .recordsNotRead, "it still runs")
        #expect(await session.deliver(composed(1)) == .notStarted(.blocked(.recordsNotRead)))
        #expect(rig.pump.arrivals(of: BolusPermissionRequest.self).isEmpty)
        await rig.run(for: 120, step: 1)
        #expect(await rig.ledger.block == nil)
        #expect(rig.ledgerStore.saved?.awaitsPumpRecords == false)
        #expect(await rig.log.events.filter { $0 == .bolusBlockChanged }.count == 2)
        guard case .started = await rig.run(upTo: 20, finishing: { await session.deliver(composed(1)) }) else {
            Issue.record("the pump's record was read")
            return
        }
    }

    /// A pump whose records can't be read this once is asked again; one whose log never says more doesn't block for good.
    @Test(arguments: [true, false]) func aTakenPumpIsAskedAgain(answersLater: Bool) async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        await says(watch, FakeWatch.holding(), rig)
        await says(watch, .watchGave(GivenBolus(pumpKey: "tandem|1693", bolusId: 10700, pumpClock: 512_442_842)), rig)
        rig.pump.answers[MessageKey(CurrentBolusStatusRequest.self)] = answersLater ? .silent : nil
        try await take(rig)
        await rig.run(for: 20, step: 1)
        #expect(await rig.ledger.block == .recordsNotRead)
        rig.pump.answers[MessageKey(CurrentBolusStatusRequest.self)] = nil
        await rig.run(for: 300, step: 2)
        #expect(await rig.ledger.block == nil)
    }

    /// Another pump's bolus says nothing of this one.
    /// The watch comes back while it's being handed a bolus. Asked about that one then, it would rightly say that it has
    /// none, and this phone would take a bolus that's about to go for one that never went.
    @Test func aBolusThatsBeingHandedOverIsntAskedAbout() async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        let session = rig.session
        await says(watch, FakeWatch.holding(), rig)
        let dose = composed(1), key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")
        let begun = try await rig.ledger.begin(
            dose.request, usedIncludedStaleBG: false, byWatch: true, watchRecord: 5, now: rig.clock.date)
        #expect(begun == .proceed)
        watch.waits = true
        let startedAt = await session.uptime()
        let delivery = Task { await session.runDeliveryThroughWatch(dose, key: key, startedAt: startedAt) }
        for _ in 0..<200 where watch.decision == nil { await Task.yield() }
        let name = try #require(watch.given.first?.name)
        await says(watch, .watchIsThere(false), rig)
        await says(watch, .watchIsThere(true), rig)
        #expect(watch.askedAbout.isEmpty)
        // Once it's the watch's, that's how this phone learns what it missed.
        try #require(watch.decision).resume(returning: .taken)
        await rig.settle()
        await says(watch, .watchIsThere(false), rig)
        #expect(await delivery.value.isUnknown)
        await says(watch, .watchIsThere(true), rig)
        #expect(watch.askedAbout == [name])
        await says(watch, .watchedBolus(name, WatchedBolus(outcome: .delivered(units: 1))), rig)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 1))
        #expect(watch.given.count == 1)
    }

    @Test func anotherPumpsBolusIsntLookedFor() async throws {
        let (rig, watch) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        await says(watch, .watchGave(GivenBolus(pumpKey: "tandem|77", bolusId: 10700, pumpClock: 512_442_842)), rig)
        try await take(rig)
        await rig.run(for: 20, step: 0.5)
        #expect(await rig.ledger.block == nil)
    }

    /// The other way round, the watch is told which bolus this phone gave last.
    @Test func theWatchIsToldOfThisPhonesLastBolus() async throws {
        let (rig, watch) = await rigs()
        let session = rig.session
        guard case .started = await rig.run(upTo: 20, finishing: { await session.deliver(composed(1)) }) else {
            Issue.record("not started")
            return
        }
        await rig.run(for: 120, step: 1)
        await says(watch, .watchWantsPump(3), rig)
        await rig.run(for: 5, step: 0.5)
        #expect(watch.said == [3: .letGo])
        let told = try #require(watch.saidBolus)
        #expect(told.pumpKey == "tandem|1693" && told.bolusId == 10650 && told.pumpClock > 0)
    }

    /// Saved as an outcome that couldn't be: a restart mustn't forget it.
    @Test func takingAPumpBlocksEvenUnsaved() async throws {
        let (rig, _) = await rigs(record: PumpSessionRecord(pairing: Self.watched))
        rig.ledgerStore.failFromSave = 0
        #expect(await rig.session.takeFromWatch(withoutAnswer: true) == .letGo)
        #expect(await rig.ledger.block == .outcomeNotSaved)
    }
}
