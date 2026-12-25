import CFabolusLink
import Foundation
import PumpSession
import TandemBLE
import TandemLink
import TandemMessages
import Testing
import faBolusCore

@testable import PebblePump

@MainActor
private final class HandClock: LinkClock {
    final class Token: LinkClockToken {
        var action: (@MainActor () -> Void)?
        func cancel() { action = nil }
    }
    var now: LinkTime = 100
    private var waiting: [(at: LinkTime, token: Token)] = []
    func schedule(after seconds: Double, _ action: @escaping @MainActor () -> Void) -> any LinkClockToken {
        let token = Token()
        token.action = action
        waiting.append((now + seconds, token))
        return token
    }
    func pass(_ seconds: Double) {
        now += seconds
        let due = waiting.filter { $0.at <= now }
        waiting.removeAll { $0.at <= now }
        for one in due { one.token.action?() }
    }
    var numWaiting: Int { waiting.filter { $0.token.action != nil }.count }
}

/// The watch, played by the test.
@MainActor
private final class Watch: WatchedPumpCarrier {
    var takes = true
    var answersAtOnce = false
    var heard: [(message: fch_message, cargo: [UInt8])] = []
    let clock = HandClock()
    let pump: WatchedPump
    private var heardOf: [PumpLinkEvent] = []
    private var numTold = 0

    init() {
        pump = WatchedPump(clock: clock)
        pump.use(self)
        let happenings = pump.happenings
        Task { [weak self] in for await event in happenings { self?.hear(event) } }
    }

    func carry(_ message: Data) -> Bool {
        guard takes else { return false }
        let bytes = [UInt8](message)
        bytes.withUnsafeBufferPointer {
            var m = fch_message()
            #expect(fch_read($0.baseAddress, $0.count, &m))
            heard.append((m, Array(UnsafeBufferPointer(start: m.cargo, count: Int(m.len)))))
        }
        if answersAtOnce, let asked = heard.last?.message {
            if asked.kind == FCH_ASK { answer(asked.id, 37, [120, 0, 1, 20]) }
            if asked.kind == FCH_GIVE {
                var given = fch_message()
                (given.kind, given.id) = (FCH_GIVEN, asked.id)
                say(given)
            }
        }
        return true
    }

    func say(_ message: fch_message, _ cargo: [UInt8] = []) {
        var m = message
        var out = [UInt8](repeating: 0, count: Int(FCH_MAX))
        let len = cargo.withUnsafeBufferPointer {
            m.cargo = $0.baseAddress
            m.len = UInt8(cargo.count)
            return fch_write(&m, &out)
        }
        let data = Data(out.prefix(len))
        #expect(WatchedPump.isOne(data))
        pump.received(data)
    }

    func state(
        phase: UInt8 = 6, connection: UInt32 = 1, model: UInt8 = 1, failure: UInt8 = 0, clock: UInt32 = 5000,
        holds: Bool = true, serial: UInt32 = 1693, lastBolus: UInt32 = 0, record: UInt32 = 5
    ) {
        var m = fch_message()
        m.kind = FCH_STATE
        m.state = fch_state(
            version: 1, phase: phase, failure: failure, model: model, holds: holds, connection: connection,
            api_major: 2,
            api_minor: 5, serial: serial, arm_version: 8, msp_version: 9, model_number: 1_000_354, pump_clock: clock,
            clock_age_ms: 1500, last_bolus: fch_bolus(id: lastBolus, serial: serial, pump_clock: 4000),
            record: record)
        say(m)
    }

    func answer(
        _ id: UInt32, _ opcode: UInt8 = 0, _ cargo: [UInt8] = [], outcome: UInt8 = 0, why: UInt8 = 0, error: UInt8 = 0,
        time: UInt32? = nil, unverified: Bool = false
    ) {
        var m = fch_message()
        (m.kind, m.id, m.opcode) = (FCH_ANSWER, id, opcode)
        (m.outcome, m.why, m.error, m.unverified) = (outcome, why, error, unverified)
        (m.has_pump_time, m.pump_time) = (time != nil, time ?? 0)
        say(m, cargo)
    }

    private func hear(_ event: PumpLinkEvent) {
        switch event {
        case .watchHolds(let holding): holdings.append(holding)
        case .watchIsThere(let isThere): comings.append(isThere)
        default: heardOf.append(event)
        }
    }

    /// The next of what the session has been told, which holds only so many: what the watch holds, and whether it is there,
    /// are kept apart.
    func told(_ count: Int) async -> [PumpLinkEvent] {
        for _ in 0..<10000 where heardOf.count < numTold + count { await Task.yield() }
        let new = heardOf.dropFirst(numTold).prefix(count)
        numTold += new.count
        return Array(new)
    }
    /// What the watch held, as told among the others.
    var holdings: [WatchHolding?] = []
    var comings: [Bool] = []

    /// Asks as the session does, up to where it waits for the answer.
    func ask(
        _ message: any TandemMessages.Message, allowing: OperationRisk = .read, deadline: Double = 60
    ) async -> (id: UInt32, task: Task<RequestResult, Never>) {
        let before = heard.count
        let task = Task { await self.pump.send(message, allowing: allowing, deadline: deadline) }
        while heard.count == before { await Task.yield() }
        return (heard.last!.message.id, task)
    }

    /// With the pump ready, and that already told.
    static func ready(model: UInt8 = 1) async -> Watch {
        let watch = Watch()
        watch.pump.connect(to: target, support: SupportMatrix())
        watch.pump.watchSession(isUp: true)
        watch.state(model: model)
        _ = await watch.told(3)
        return watch
    }
    static let target = PumpTarget(peripheralID: UUID(), model: .tslim, credentials: .legacy(code: "x"))
}

@MainActor
@Suite struct WatchedPumpTests {
    @Test func thePumpIsReadyWhenTheWatchSaysSo() async throws {
        let watch = Watch()
        watch.pump.watchSession(isUp: true)
        #expect(watch.heard.map(\.message.kind) == [FCH_HELLO], "it's to know what the watch holds")
        watch.state()
        #expect(watch.pump.phase == .idle, "nobody asked for a pump")
        watch.pump.connect(to: Watch.target, support: SupportMatrix())
        #expect(watch.heard.map(\.message.kind) == [FCH_HELLO, FCH_HELLO] && watch.pump.phase == .connecting)
        watch.state(phase: 4)
        watch.state()
        let told = await watch.told(4)
        guard case .link(.ready(let identity))? = told.last else { throw Missing() }
        #expect(watch.comings == [true])
        #expect(told.prefix(3) == [.link(.phase(.connecting)), .link(.phase(.authenticating)), .link(.phase(.ready))])
        #expect(identity.model == .tslim && identity.apiVersion == ApiVersion(major: 2, minor: 5))
        #expect(identity.unit?.serialNumber == 1693 && identity.reportedModelNumber == 1_000_354)
        #expect(watch.pump.clockReading?.pumpTime == 5000 && watch.pump.clockReading?.receivedAt == 98.5)
        // Said again, it's the same connection. Another number is another, with its own reads.
        watch.state()
        watch.state(connection: 2)
        #expect(
            await watch.told(4) == [
                .dropped(.linkLost(nil)), .link(.phase(.backingOff)), .link(.phase(.ready)), .link(.ready(identity))
            ])
    }

    @Test func whatItCantBeSureOfIsntReady() {
        let watch = Watch()
        watch.pump.connect(to: Watch.target, support: SupportMatrix())
        watch.pump.watchSession(isUp: true)
        watch.state(model: 7)
        #expect(watch.pump.phase == .connecting)
        watch.state(clock: 0)
        #expect(watch.pump.phase == .connecting)
        watch.state(phase: 0, holds: false)
        #expect(watch.pump.phase == .backingOff)
        watch.state(phase: 8, failure: 1)
        #expect(watch.pump.phase == .failed(.authenticationRejected))
    }

    @Test func aRequestGetsThePumpsAnswer() async throws {
        let watch = await Watch.ready()
        let (id, task) = await watch.ask(InsulinStatusRequest(), deadline: 30)
        let asked = try #require(watch.heard.last)
        #expect(asked.message.opcode == 36 && asked.message.channel == 0 && asked.message.deadline_sec == 30)
        watch.answer(id, 37, [120, 0, 1, 20])
        guard case .reply(let reply) = await task.value, let insulin = reply.message as? InsulinStatusResponse else {
            throw Missing()
        }
        #expect(insulin.currentInsulinAmount == 120 && reply.characteristic == .currentStatus)
        #expect(!reply.unverifiedSignature && watch.clock.numWaiting == 0)

        // With what it carries, and a signed answer as the watch checked it, or couldn't.
        let dismiss = try #require(DismissNotificationRequest(kind: .alert, notificationId: 17))
        for unverified in [false, true] {
            let (id, task) = await watch.ask(dismiss, allowing: .benign)
            #expect(watch.heard.last?.cargo == dismiss.cargo && watch.heard.last?.message.channel == 4)
            watch.answer(id, 185, [0], time: 777, unverified: unverified)
            guard case .reply(let reply) = await task.value else { throw Missing() }
            #expect((reply.message as? DismissNotificationResponse)?.status == 0)
            #expect(reply.unverifiedSignature == unverified && reply.signedPumpTime == (unverified ? nil : 777))
        }
    }

    /// One number, two meanings: a Mobi's snooze settings, by what was asked.
    @Test func aSharedNumberIsWhatWasAskedFor() async throws {
        let watch = await Watch.ready()
        let (id, task) = await watch.ask(SnoozeSettingsRequest())
        watch.answer(id, 117, [1, 20])
        guard case .reply(let reply) = await task.value, let snooze = reply.message as? SnoozeSettingsResponse else {
            throw Missing()
        }
        #expect(snooze.enabled && snooze.minutes == 20)
    }

    @Test func eachWayItMayEndIsToldApart() async {
        let watch = await Watch.ready()
        for (outcome, why, error, result) in [
            (1, 0, 3, .pumpError(ErrorResponse(cargo: [36, 3]))), (2, 1, 0, .notSent(.notReady)),
            (2, 2, 0, .notSent(.signedWriteNotAllowed)), (2, 3, 0, .notSent(.unsupported)),
            (2, 9, 0, .notSent(.connectionLost)), (3, 10, 0, .unknown(.timedOut)), (3, 12, 0, .unknown(.invalidReply)),
            (3, 9, 0, .unknown(.connectionLost)), (9, 99, 0, .unknown(.connectionLost))
        ] as [(UInt8, UInt8, UInt8, RequestResult)] {
            let (id, task) = await watch.ask(InsulinStatusRequest())
            watch.answer(id, outcome: outcome, why: why, error: error)
            #expect(await task.value == result, "\(outcome) \(why)")
        }
        // An answer to something else, or cut short, is none.
        for (opcode, cargo) in [(35, [1, 2, 3, 4, 5, 6, 7, 8]), (37, [1])] as [(UInt8, [UInt8])] {
            let (id, task) = await watch.ask(InsulinStatusRequest())
            watch.answer(id, opcode, cargo)
            #expect(await task.value == .unknown(.invalidReply))
        }
    }

    private static func glucose(calibrating: Bool, bolusId: Int) -> RemoteBgEntryRequest? {
        RemoteBgEntryRequest(
            bg: 120, useForCgmCalibration: calibrating, isAutopopBg: false, pumpTimeSecondsSinceBoot: 1,
            bolusId: bolusId)
    }

    /// Changes go to a Mobi, as on a connection of this phone's own. A bolus's own messages never do, nor what would end
    /// the pairing.
    @Test func changesGoToAMobi() async throws {
        let watch = await Watch.ready(model: 2)
        let tempRate = try SetTempRateRequest(minutes: 30, percent: 50)
        let (id, task) = await watch.ask(tempRate, allowing: .delivery)
        #expect(watch.heard.last?.cargo == tempRate.cargo && watch.heard.last?.message.opcode == 0xA4)
        watch.answer(id, 0xA5, [0, 1, 0, 0], time: 777)
        guard case .reply(let reply) = await task.value else { throw Missing() }
        #expect((reply.message as? SetTempRateResponse)?.status == 0)
        let calibrates = try #require(Self.glucose(calibrating: true, bolusId: 0))
        let (other, entry) = await watch.ask(calibrates, allowing: .settings)
        watch.answer(other, 0xB7, [0], time: 777)
        guard case .reply = await entry.value else { throw Missing() }

        let before = watch.heard.count
        let ofABolus = try #require(Self.glucose(calibrating: false, bolusId: 5))
        for message in [
            BolusPermissionRequest(), InitiateBolusRequest(), CancelBolusRequest(), ofABolus, DisconnectPumpRequest(),
            ActivateShelfModeRequest()
        ] as [any TandemMessages.Message] {
            #expect(await watch.pump.send(message, allowing: .delivery, deadline: 5) == .notSent(.unsupported))
        }
        #expect(watch.heard.count == before)
    }

    /// What the pump answers is known to work from then on, so it doesn't wait while a bolus is followed.
    @Test func whatIsAnsweredIsKnownToWork() async throws {
        let watch = await Watch.ready(model: 2)
        let read = LoadStatusRequest()
        func status() -> SupportStatus? {
            watch.pump.identity.map {
                watch.pump.support.entry(
                    for: MessageKey(read), unit: $0.unit, model: $0.model, apiVersion: $0.apiVersion
                ).status
            }
        }
        #expect(status() == .untested)
        let (id, task) = await watch.ask(read)
        watch.answer(id, 21, [1, 5, 0])
        guard case .reply = await task.value else { throw Missing() }
        #expect(status() == .supported)
        #expect(await watch.told(1) == [.link(.supportMatrixChanged(watch.pump.support))])
    }

    /// A t:slim is changed on its own screen.
    @Test func noChangeGoesToATslim() async {
        let watch = await Watch.ready()
        let before = watch.heard.count
        #expect(
            await watch.pump.send(SuspendPumpingRequest(), allowing: .delivery, deadline: 5) == .notSent(.unsupported))
        #expect(await watch.pump.send(CancelBolusRequest(), allowing: .delivery, deadline: 5) != .unknown(.timedOut))
        #expect(
            await watch.pump.send(ChangeTimeDateRequest(), allowing: .settings, deadline: 5) == .notSent(.unsupported))
        #expect(
            await watch.pump.send(SuspendPumpingRequest(), allowing: .read, deadline: 5)
                == .notSent(.writeBlocked(.delivery)))
        #expect(watch.heard.count == before)
    }

    @Test func aPumpOrAWatchThatGoesLeavesNothingWaiting() async {
        for goes in 0..<3 {
            let watch = await Watch.ready()
            let (id, task) = await watch.ask(InsulinStatusRequest())
            switch goes {
            case 0: watch.state(phase: 7)
            case 1: watch.pump.watchSession(isUp: false)
            default: watch.pump.stop()
            }
            #expect(await task.value == .unknown(.connectionLost))
            #expect(await watch.told(1) == [.dropped(goes == 2 ? .requested : .linkLost(nil))])
            #expect(watch.pump.identity == nil && watch.pump.lastIdentity != nil && watch.pump.clockReading == nil)
            #expect(await watch.pump.send(InsulinStatusRequest(), allowing: .read, deadline: 5) == .notSent(.notReady))
            // Its answer after all is nobody's.
            watch.answer(id, 37, [1, 0, 1, 1])
            #expect(watch.clock.numWaiting == 0)
        }
        // Back again, it says hello again.
        let watch = await Watch.ready()
        watch.pump.watchSession(isUp: false)
        watch.pump.watchSession(isUp: true)
        #expect(watch.heard.filter { $0.message.kind == FCH_HELLO }.count == 2)
        // One the link won't take never went.
        watch.state()
        watch.takes = false
        #expect(
            await watch.pump.send(InsulinStatusRequest(), allowing: .read, deadline: 5) == .notSent(.connectionLost))
    }

    /// The answer is there before the message is even handed over.
    @Test func anAnswerAtOnceIsHeard() async {
        let watch = await Watch.ready()
        watch.answersAtOnce = true
        guard case .reply = await watch.pump.send(InsulinStatusRequest(), allowing: .read, deadline: 5) else {
            return #expect(Bool(false), "not heard")
        }
        #expect(await watch.pump.letGo() == .letGo)
        #expect(watch.clock.numWaiting == 0)
    }

    @Test func aWatchThatNeverAnswersIsGivenUpOn() async {
        let watch = await Watch.ready()
        let (id, task) = await watch.ask(InsulinStatusRequest(), deadline: 60)
        watch.clock.pass(60 + WatchedPump.answerSlack - 1)
        watch.clock.pass(1)
        #expect(await task.value == .unknown(.timedOut))
        watch.answer(id, 37, [1, 0, 1, 1])

        // One that's cancelled ends at once, and what the pump made of it is still told.
        let (other, cancelled) = await watch.ask(InsulinStatusRequest())
        cancelled.cancel()
        #expect(await cancelled.value == .unknown(.cancelled))
        watch.answer(other, 37, [1, 0, 1, 1])
        guard case .link(.cancelledRequestAnswered(let which, .reply))? = await watch.told(1).first else {
            return #expect(Bool(false), "not told")
        }
        #expect(which == RequestID(other))
    }

    @Test func whatThePumpSaysByItselfIsPassedOn() async {
        let watch = await Watch.ready()
        var m = fch_message()
        (m.kind, m.events) = (FCH_EVENTS, QualifyingEvent.cgmChange.rawValue)
        watch.say(m)
        #expect(await watch.told(1) == [.link(.qualifyingEvents(.cgmChange))])
        m = fch_message()
        (m.kind, m.channel, m.opcode) = (FCH_HEARD, 2, UInt8(HistoryLogStreamResponse.props.opCode))
        watch.say(m, [1, 5] + [UInt8](repeating: 0, count: 26))
        guard case .link(.unsolicited(let reply))? = await watch.told(1).first else {
            return #expect(Bool(false), "not told")
        }
        #expect(reply.message is HistoryLogStreamResponse && reply.characteristic == .historyLog)
        watch.pump.received(Data("{}".utf8))
        #expect(!WatchedPump.isOne(Data("{}".utf8)) && !WatchedPump.isOne(Data()))
    }

    /// Which pump the watch holds is told whether or not this phone goes by it.
    @Test func whatTheWatchHoldsIsTold() async {
        let watch = Watch()
        watch.pump.watchSession(isUp: true)
        watch.state(phase: 0, holds: false)
        watch.state(phase: 4, holds: false)
        watch.state(phase: 2, serial: 0)
        watch.state(model: 2)
        watch.state(phase: 8, failure: 1)
        watch.state(phase: 8, failure: 5)
        var ask = fch_message()
        (ask.kind, ask.id) = (FCH_GIVE, 77)
        watch.say(ask)
        #expect(await watch.told(1) == [.watchWantsPump(77)])
        #expect(
            watch.holdings == [
                nil, nil, WatchHolding(model: .tslimX2, serial: nil, link: .away),
                WatchHolding(model: .mobi, serial: 1693, link: .ready),
                WatchHolding(model: .tslimX2, serial: 1693, link: .refused),
                WatchHolding(model: .tslimX2, serial: 1693, link: .away)
            ])
        for (answer, outcome) in [
            (.letGo, 0), (.keptForBolus, 1), (.keptForUnknownBolus, 2), (.notDeleted, 3)
        ] as [(LetGoAnswer, UInt8)] {
            let last = GivenBolus(pumpKey: "tandem|1693", bolusId: 10650, pumpClock: 4000)
            watch.pump.answer(77, answer, lastBolus: outcome == 0 ? last : nil)
            #expect(watch.heard.last?.message.kind == FCH_GIVEN && watch.heard.last?.message.id == 77)
            #expect(watch.heard.last?.message.outcome == outcome)
            #expect(watch.heard.last?.message.last_bolus.id == (outcome == 0 ? 10650 : 0))
            #expect(watch.heard.last?.message.last_bolus.serial == (outcome == 0 ? 1693 : 0))
        }
    }

    /// The watch's last bolus is told once, whichever message brings it, and also with the pump let go of.
    @Test func theWatchsLastBolusIsTold() async {
        let watch = Watch()
        watch.pump.watchSession(isUp: true)
        watch.state(lastBolus: 0)
        watch.state(lastBolus: 10650)
        watch.state(phase: 0, holds: false, lastBolus: 10650)
        var given = fch_message()
        (given.kind, given.last_bolus) = (FCH_GIVEN, fch_bolus(id: 10651, serial: 1693, pump_clock: 5000))
        watch.say(given)
        #expect(
            await watch.told(2) == [
                .watchGave(GivenBolus(pumpKey: "tandem|1693", bolusId: 10650, pumpClock: 4000)),
                .watchGave(GivenBolus(pumpKey: "tandem|1693", bolusId: 10651, pumpClock: 5000))
            ])
    }

    /// Which record the watch has is known as long as this watch is there, and "never had it" says which one never did.
    @Test func whichRecordNeverHadABolus() async {
        let watch = Watch()
        #expect(watch.pump.recordID == nil)
        watch.pump.watchSession(isUp: true)
        watch.state()
        #expect(watch.pump.recordID == 5)
        watch.state(record: 0)
        #expect(watch.pump.recordID == nil)
        watch.state(record: 6)
        var never = fch_message()
        never.kind = FCH_OUTCOME
        never.bolus.state = UInt8(FCH_NOT_KNOWN)
        never.bolus.pump_clock = 6
        withUnsafeMutableBytes(of: &never.request) { $0.copyBytes(from: "phone/1".utf8) }
        watch.say(never)
        #expect(await watch.told(1) == [.watchedBolus("phone/1", WatchedBolus(outcome: nil, record: 6))])
        // The next may be another watch.
        watch.pump.watchSession(isUp: false)
        watch.pump.watchSession(isUp: true)
        #expect(watch.pump.recordID == nil)
    }

    @Test func theWatchIsAskedToLetGo() async {
        let watch = Watch()
        #expect(await watch.pump.letGo() == .noAnswer, "there's no watch")
        watch.pump.watchSession(isUp: true)
        for (outcome, answer) in [
            (0, .letGo), (1, .keptForBolus), (2, .keptForUnknownBolus), (3, .notDeleted), (9, .keptForUnknownBolus)
        ] as [(UInt8, LetGoAnswer)] {
            let before = watch.heard.count
            let task = Task { await watch.pump.letGo() }
            while watch.heard.count == before { await Task.yield() }
            var given = fch_message()
            (given.kind, given.id, given.outcome) = (FCH_GIVEN, watch.heard.last!.message.id &- 1, 0)
            watch.say(given)
            given.id += 1
            given.outcome = outcome
            #expect(watch.heard.last?.message.kind == FCH_GIVE)
            watch.say(given)
            #expect(await task.value == answer)
        }
        for ends in [true, false] {
            let before = watch.heard.count
            let task = Task { await watch.pump.letGo() }
            while watch.heard.count == before { await Task.yield() }
            if ends { watch.clock.pass(WatchedPump.letGoWait) } else { watch.pump.watchSession(isUp: false) }
            #expect(await task.value == .noAnswer)
            #expect(watch.clock.numWaiting == 0)
        }
    }

    private struct Missing: Error {}
}
