// The pump through the watch that holds its pairing: what the phone's own connection is to the session otherwise. The
// session's requests go to the watch as they are, and the watch signs them, sends them in its turn and gives back what
// the pump said. The messages are faBolusPebble's link/PUMP.md, written and read by the C the watch runs too.

import CFabolusLink
import Foundation
import PumpSession
import TandemBLE
import TandemLink
import TandemMessages
import faBolusCore

/// What carries the messages: the link with the watch.
@MainActor
public protocol WatchedPumpCarrier: AnyObject {
    /// Takes a message to send after those before it. False when there's no session with the watch.
    func carry(_ message: Data) -> Bool
}

@MainActor
public final class WatchedPump: WatchHeldPump {
    public let happenings: AsyncStream<PumpLinkEvent>
    public private(set) var phase: LinkPhase = .idle
    public private(set) var support = SupportMatrix()
    public private(set) var identity: PumpIdentity?
    public private(set) var recordID: UInt32?
    public private(set) var lastIdentity: PumpIdentity?
    public private(set) var clockReading: (pumpTime: UInt32, receivedAt: LinkTime)?
    public var now: LinkTime { clock.now }
    /// The watch keeps what the pump doesn't know, and sends nothing of it again.
    public var sittingOut: Set<MessageKey> { [] }
    public var holdWindow: Double { LinkConfiguration().policy(for: identity?.model ?? target?.model).holdWindow }

    private struct Asked {
        let message: any TandemMessages.Message
        let continuation: CheckedContinuation<RequestResult, Never>
        let timer: any LinkClockToken
    }

    private let clock: any LinkClock
    private let sink: AsyncStream<PumpLinkEvent>.Continuation
    private weak var carrier: (any WatchedPumpCarrier)?
    private var target: PumpTarget?
    private var isWatchThere = false
    private var state = fch_state()
    private var asked: [UInt32: Asked] = [:]
    /// Cancelled once they had gone: their answer still says what the pump did.
    private var cancelled: [UInt32: any TandemMessages.Message] = [:]
    private var lastID: UInt32 = 0
    private var toldBolus: GivenBolus?
    private var askedToLetGo:
        [UInt32: (continuation: CheckedContinuation<LetGoAnswer, Never>, timer: any LinkClockToken)] =
            [:]
    private var askedToGive:
        [UInt32: (continuation: CheckedContinuation<WatchDecision, Never>, timer: any LinkClockToken)] =
            [:]
    private var askedToCancel:
        [UInt32: (continuation: CheckedContinuation<Cancelled, Never>, timer: any LinkClockToken)] =
            [:]
    public typealias Cancelled = (result: CancelResult, bolusId: Int?)
    /// How long the watch may take to say whether it took a bolus: it only looks at its record.
    static let giveWait: Double = 20
    /// And to stop one: each of its tries may wait for the pump's answer, and for one before it.
    static let cancelWait: Double = 600
    /// How long the watch may take to let go: it may have to look at its record of boluses first.
    static let letGoWait: Double = 20
    /// How long after a request's deadline its answer may still be on its way through the watch.
    static let answerSlack: Double = 15

    public init(clock: any LinkClock = ContinuousLinkClock()) {
        self.clock = clock
        var sink: AsyncStream<PumpLinkEvent>.Continuation!
        happenings = AsyncStream { sink = $0 }
        self.sink = sink
    }

    // MARK: From the link with the watch

    /// Who carries the messages. Set before anything comes.
    public func use(_ carrier: any WatchedPumpCarrier) { self.carrier = carrier }

    /// A session with the watch began or ended.
    public func watchSession(isUp: Bool) {
        // Another session knows nothing of what was asked in the last.
        lose()
        isWatchThere = isUp
        // It may be another watch.
        recordID = nil
        for id in askedToLetGo.keys { endLetGo(id, .noAnswer) }
        for id in askedToGive.keys { endGive(id, .noAnswer) }
        for id in askedToCancel.keys { endCancel(id, (.notConnected, nil)) }
        sink.yield(.watchIsThere(isUp))
        // Whoever has the pump, each is to know what the other holds.
        if isUp { hello() }
        if target != nil { set(.connecting) }
    }

    /// Whether a message is one of these. The others are the remote contract's.
    public static func isOne(_ message: Data) -> Bool {
        message.withUnsafeBytes { fch_is($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }

    public func received(_ message: Data) {
        let bytes = [UInt8](message)
        bytes.withUnsafeBufferPointer { buffer in
            var m = fch_message()
            guard fch_read(buffer.baseAddress, buffer.count, &m) else { return }
            let cargo = Array(UnsafeBufferPointer(start: m.cargo, count: Int(m.len)))
            switch m.kind {
            case FCH_STATE: take(m.state)
            case FCH_ANSWER: answered(m, cargo)
            case FCH_GIVE: sink.yield(.watchWantsPump(m.id))
            case FCH_GIVEN: given(m)
            case FCH_DECIDED: endGive(m.id, Self.decision(m))
            case FCH_OUTCOME: heardOf(m)
            case FCH_CANCELLED: endCancel(m.id, (Self.cancelled(m.outcome), m.bolus_id == 0 ? nil : Int(m.bolus_id)))
            case FCH_EVENTS where phase == .ready:
                tell(.qualifyingEvents(QualifyingEvent(rawValue: m.events)))
            case FCH_HEARD where phase == .ready:
                guard let channel = Self.channel(m.channel),
                    let reply = Self.reply(opcode: m.opcode, cargo: cargo, on: channel)
                else { return }
                tell(.unsolicited(reply))
            default: break
            }
        }
    }

    private func hello() {
        var m = fch_message()
        m.kind = FCH_HELLO
        m.version = UInt8(FCH_VERSION)
        _ = send(m)
    }

    private func send(_ message: fch_message, cargo: [UInt8] = []) -> Bool {
        guard isWatchThere, let carrier, cargo.count <= Int(FCH_MAX_CARGO) else { return false }
        var m = message
        var out = [UInt8](repeating: 0, count: Int(FCH_MAX))
        let len = cargo.withUnsafeBufferPointer {
            m.cargo = $0.baseAddress
            m.len = UInt8(cargo.count)
            return fch_write(&m, &out)
        }
        return len > 0 && carrier.carry(Data(out.prefix(len)))
    }

    // MARK: How the pump is

    private func take(_ new: fch_state) {
        let before = state
        state = new
        // In the order of pump/'s fp_link_phase. One this app doesn't know isn't a pump that's ready.
        let phases: [LinkPhase] = [
            .idle, .waitingForBluetooth, .connecting, .discovering, .authenticating, .handshaking, .ready, .backingOff
        ]
        let model = Self.model(new.model)
        // One this app doesn't know says nothing it could rely on.
        if new.version == UInt8(FCH_VERSION) { sink.yield(.watchHolds(new.holds ? Self.holding(new, model) : nil)) }
        gave(new.last_bolus)
        recordID = new.version == UInt8(FCH_VERSION) && new.record != 0 ? new.record : nil
        guard target != nil else { return }
        var next = Int(new.phase) < phases.count ? phases[Int(new.phase)] : .failed(Self.failure(new, model: model))
        // A watch without a pump has none to wait for.
        if next == .idle { next = .backingOff }
        if new.version != UInt8(FCH_VERSION) || (next == .ready && (model == nil || new.pump_clock == 0)) {
            next = .connecting
        }
        guard next == .ready else {
            lose()
            return set(next)
        }
        if phase == .ready, before.connection == new.connection { return }
        lose()
        let unit = PumpUnit(
            serialNumber: new.serial, armSoftwareVersion: new.arm_version, mspSoftwareVersion: new.msp_version)
        let pump = PumpIdentity(
            model: model, apiVersion: ApiVersion(major: Int(new.api_major), minor: Int(new.api_minor)), unit: unit,
            reportedModelNumber: new.model_number)
        identity = pump
        lastIdentity = pump
        clockReading = (new.pump_clock, now - Double(new.clock_age_ms) / 1000)
        set(.ready)
        tell(.ready(pump))
    }

    /// The connection, or the way to it, is gone, and with it whatever was asked.
    private func lose() {
        let waiting = asked
        asked = [:]
        cancelled = [:]
        for one in waiting.values {
            one.timer.cancel()
            one.continuation.resume(returning: .unknown(.connectionLost))
        }
        guard phase == .ready else { return }
        identity = nil
        clockReading = nil
        phase = .backingOff
        sink.yield(.dropped(.linkLost(nil)))
        tell(.phase(phase))
    }

    private func set(_ new: LinkPhase) {
        guard new != phase else { return }
        phase = new
        tell(.phase(new))
    }

    private func tell(_ event: LinkEvent) { sink.yield(.link(event)) }

    static func model(_ number: UInt8) -> TandemMessages.PumpModel? { [1: .tslim, 2: .mobi][number] }

    /// In the order of pump/'s fp_link_failure.
    private static func failure(_ state: fch_state, model: TandemMessages.PumpModel?) -> LinkFailure {
        let model = model ?? .tslim
        switch state.failure {
        case 2: return .pairingDropped
        case 3: return .identityMismatch(stored: model, seen: model)
        case 4: return .modelNumberMismatch(model: model, reported: state.model_number)
        case 5:
            return .unsupportedAPI(
                model: model, ApiVersion(major: Int(state.api_major), minor: Int(state.api_minor)))
        case 6: return .pairingSchemeNotAllowed(model)
        default: return .authenticationRejected
        }
    }

    private static func holding(_ state: fch_state, _ model: TandemMessages.PumpModel?) -> WatchHolding {
        // In the order of pump/'s fp_link_phase and fp_link_failure.
        let link: WatchHolding.Link =
            state.phase == 6 ? .ready : state.phase == 8 && state.failure == 1 ? .refused : .away
        let models: [TandemMessages.PumpModel: faBolusCore.PumpModel] = [.tslim: .tslimX2, .mobi: .mobi]
        return WatchHolding(
            model: model.flatMap { models[$0] } ?? .unknown, serial: state.serial == 0 ? nil : state.serial, link: link)
    }

    // MARK: Who holds the pump

    public func letGo() async -> LetGoAnswer {
        lastID &+= 1
        let id = lastID
        return await withCheckedContinuation { continuation in
            var m = fch_message()
            (m.kind, m.id) = (FCH_GIVE, id)
            let timer = clock.schedule(after: Self.letGoWait) { [weak self] in self?.endLetGo(id, .noAnswer) }
            askedToLetGo[id] = (continuation, timer)
            if !send(m) { endLetGo(id, .noAnswer) }
        }
    }

    private func endLetGo(_ id: UInt32, _ answer: LetGoAnswer) {
        guard let one = askedToLetGo.removeValue(forKey: id) else { return }
        one.timer.cancel()
        one.continuation.resume(returning: answer)
    }

    /// In the order of fch_given.
    private static let answers: [LetGoAnswer] = [.letGo, .keptForBolus, .keptForUnknownBolus, .notDeleted]

    private func given(_ m: fch_message) {
        // One from a later watch isn't a yes.
        let answer = Int(m.outcome) < Self.answers.count ? Self.answers[Int(m.outcome)] : .keptForUnknownBolus
        gave(m.last_bolus)
        endLetGo(m.id, answer)
    }

    /// The watch's last bolus, told on once.
    private func gave(_ bolus: fch_bolus) {
        guard bolus.id != 0, bolus.serial != 0 else { return }
        let given = GivenBolus(
            pumpKey: StoredPairing.pumpKey(serial: bolus.serial), bolusId: Int(bolus.id), pumpClock: bolus.pump_clock)
        guard given != toldBolus else { return }
        toldBolus = given
        sink.yield(.watchGave(given))
    }

    public func answer(_ id: UInt32, _ answer: LetGoAnswer, lastBolus: GivenBolus?) {
        var m = fch_message()
        guard let place = Self.answers.firstIndex(of: answer) else { return }
        (m.kind, m.id, m.outcome) = (FCH_GIVEN, id, UInt8(place))
        if let lastBolus, let serial = StoredPairing.serial(pumpKey: lastBolus.pumpKey) {
            m.last_bolus = fch_bolus(id: UInt32(lastBolus.bolusId), serial: serial, pump_clock: lastBolus.pumpClock)
        }
        _ = send(m)
    }

    // MARK: Boluses

    public func give(
        _ dose: ComposedDose, name: String, confirmedAgo: TimeInterval, insulinReadAgo: TimeInterval?
    ) async -> WatchDecision {
        guard phase == .ready, let told = Self.message(dose, confirmedAgo: confirmedAgo, insulinReadAgo: insulinReadAgo)
        else { return .notSent }
        lastID &+= 1
        let id = lastID
        return await withCheckedContinuation { continuation in
            var m = fch_message()
            (m.kind, m.id, m.dose) = (FCH_BOLUS, id, told)
            Self.set(&m, name)
            let timer = clock.schedule(after: Self.giveWait) { [weak self] in self?.endGive(id, .noAnswer) }
            askedToGive[id] = (continuation, timer)
            if !send(m) { endGive(id, .notSent) }
        }
    }

    public func cancel(_ which: WatchedCancel) async -> Cancelled {
        lastID &+= 1
        let id = lastID
        return await withCheckedContinuation { continuation in
            var m = fch_message()
            (m.kind, m.id) = (FCH_CANCEL, id)
            switch which {
            case .whateverRuns: m.cancels = 0
            case .bolus(let bolus): (m.cancels, m.bolus_id) = (1, UInt32(clamping: bolus))
            case .request(let name):
                m.cancels = 2
                Self.set(&m, name)
            }
            let timer = clock.schedule(after: Self.cancelWait) { [weak self] in self?.endCancel(id, (.unconfirmed, nil))
            }
            askedToCancel[id] = (continuation, timer)
            if !send(m) { endCancel(id, (.notConnected, nil)) }
        }
    }

    public func askAbout(_ name: String) {
        var m = fch_message()
        m.kind = FCH_HOW
        Self.set(&m, name)
        _ = send(m)
    }

    private func endGive(_ id: UInt32, _ decision: WatchDecision) {
        guard let one = askedToGive.removeValue(forKey: id) else { return }
        one.timer.cancel()
        one.continuation.resume(returning: decision)
    }

    private func endCancel(_ id: UInt32, _ ended: Cancelled) {
        guard let one = askedToCancel.removeValue(forKey: id) else { return }
        one.timer.cancel()
        one.continuation.resume(returning: ended)
    }

    private static func set(_ m: inout fch_message, _ name: String) {
        withUnsafeMutableBytes(of: &m.request) { $0.copyBytes(from: name.utf8.prefix(Int(FCH_ID_SIZE) - 1)) }
    }

    /// A dose in whole milliunits, grams and mg/dL. `nil` for one that can't be told whole.
    static func message(_ dose: ComposedDose, confirmedAgo: TimeInterval, insulinReadAgo: TimeInterval?) -> fch_dose? {
        func whole(_ value: Double?, times: Double = 1) -> Int32? {
            guard let value else { return Int32(FCH_NONE) }
            return Int32(exactly: (value * times).rounded()).flatMap { $0 >= 0 ? $0 : nil }
        }
        let request = dose.request
        var shape: (now: Double, later: Double?, seconds: Double?)
        switch request.shape {
        case .now(let units): shape = (units, nil, nil)
        case .extended(let now, let later, let duration): shape = (now, later, duration)
        }
        // As `BolusCommands` has it: with no carbs there's no part for them, and nothing below none.
        guard let now = whole(shape.now, times: 1000), let later = whole(shape.later, times: 1000),
            let seconds = whole(shape.seconds), let carbs = whole(request.carbsGrams),
            let food = whole(request.foodInsulinUnits, times: 1000),
            let glucose = whole(request.bgMgdl.map(Double.init)),
            let corrected = whole(dose.correctionGlucoseMgdl.map(Double.init)),
            let insulin = whole(dose.calculatorIOBUnits.map { max(0, $0) }, times: 1000),
            let part = whole(dose.calculatorCarbUnits.map { max(0, $0) }, times: 1000)
        else { return nil }
        return fch_dose(
            age_ms: UInt32(clamping: Int64(max(0, confirmedAgo) * 1000)),
            iob_age_sec: insulinReadAgo.map { UInt32(clamping: Int64(max(0, $0))) } ?? .max, now_mu: now,
            later_mu: later,
            duration_sec: seconds, carbs: carbs, food_mu: food, glucose: glucose, iob_mu: insulin,
            correction: corrected,
            carb_part_mu: part)
    }

    /// In the order of lead/'s lb_start and ledger/'s fl_block.
    static func decision(_ m: fch_message) -> WatchDecision {
        switch m.outcome {
        case 0, 1: return .taken
        case 3: return .refused(.blocked(block(m.why)))
        case 4: return .refused(.requestIdReused)
        case 5: return .refused(.notRecorded)
        case 6: return .refused(.invalidDose)
        case 7: return .refused(.extendedNotOffered)
        case 8: return .refused(.outdated)
        case 9: return .refused(.pumpBusy)
        case 2: return .refused(.notConnected)
        // Of a later watch, which may have given it. How it went is asked for.
        default: return .noAnswer
        }
    }

    private static func block(_ why: UInt8) -> BolusBlock {
        switch why {
        case 1: return .ledgerUnreadable
        case 2: return .outcomeNotSaved
        case 3: return .bolusInProgress
        case 4: return .unknownOutcome(since: Date(timeIntervalSince1970: 0))
        case 6: return .recordsNotRead
        default: return .bolusInProgress
        }
    }

    /// In the order of lb_cancel_end.
    static func cancelled(_ end: UInt8) -> CancelResult {
        switch end {
        case 1: return .cancelled
        case 2: return .stoppedBeforeStart
        case 3: return .notCancelled
        case 4: return .noBolus
        case 5: return .notConnected
        default: return .unconfirmed
        }
    }

    private func heardOf(_ m: fch_message) {
        let name = withUnsafeBytes(of: m.request) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard let heard = Self.heard(m.bolus) else { return }
        sink.yield(.watchedBolus(name, heard))
    }

    /// In the order of ledger/'s fl_state. `nil` for a word this app doesn't know.
    static func heard(_ o: fch_outcome) -> WatchedBolus? {
        let delivered = Double(max(0, o.delivered_mu)) / 1000
        let outcome: BolusOutcome?
        switch o.state {
        case 0: outcome = .requested
        case 1: outcome = .accepted
        case 2: outcome = .delivering
        case 3: outcome = .delivered(units: delivered)
        // How much was asked for is this phone's to know.
        case 4: outcome = .stopped(delivered: delivered, requested: .infinity)
        case 5: outcome = .refused(reason: WatchedBolusReason.text(o.why))
        case 6: outcome = .failed(reason: WatchedBolusReason.text(o.why))
        case 7: outcome = .unknown(since: .distantPast)
        case UInt8(FCH_NOT_KNOWN): outcome = nil
        default: return nil
        }
        return WatchedBolus(
            outcome: outcome, record: o.state == UInt8(FCH_NOT_KNOWN) ? o.pump_clock : nil,
            bolus: o.bolus_id == 0 ? nil : (Int(o.bolus_id), o.pump_clock),
            nowPartDelivered: o.later_runs ? Double(max(0, o.now_delivered_mu)) / 1000 : nil)
    }

    // MARK: The session's side

    public func pairingStep(of peripheralID: UUID) -> PumpPairingStep? { nil }

    /// The pump is the watch's to connect to. This only starts listening to it.
    public func connect(to target: PumpTarget, support: SupportMatrix) {
        self.target = target
        self.support = support
        guard phase != .ready else { return }
        set(.connecting)
        if isWatchThere { hello() }
    }

    /// The watch pairs with a pump by itself.
    public func scanForPairing() {}

    /// Stops listening. The watch keeps its pump.
    public func stop() {
        let wasReady = phase == .ready
        target = nil
        // Not a connection that was lost: nobody is to be told of one.
        if wasReady { phase = .idle }
        lose()
        identity = nil
        clockReading = nil
        if wasReady {
            sink.yield(.dropped(.requested))
            tell(.phase(.idle))
        } else {
            set(.idle)
        }
    }

    public func setAppActive(_ active: Bool) {}
    public func retest(_ key: MessageKey) {}

    public func send(
        _ message: any TandemMessages.Message, allowing: OperationRisk, deadline: Double
    ) async -> RequestResult {
        if Task.isCancelled { return .notSent(.cancelled) }
        guard phase == .ready else { return .notSent(.notReady) }
        guard message.operationRisk <= allowing else { return .notSent(.writeBlocked(message.operationRisk)) }
        guard Self.passes(message, to: identity?.model), let channel = Self.number(message.characteristic) else {
            return .notSent(.unsupported)
        }
        lastID &+= 1
        let id = lastID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                var m = fch_message()
                m.kind = FCH_ASK
                m.id = id
                m.deadline_sec = UInt16(min(max(deadline.rounded(.up), 1), 600))
                m.channel = channel
                m.opcode = message.opCode
                let timer = clock.schedule(after: deadline + Self.answerSlack) { [weak self] in
                    self?.end(id, .unknown(.timedOut))
                }
                // Noted before it goes: the answer may come before `send` returns.
                asked[id] = Asked(message: message, continuation: continuation, timer: timer)
                if !send(m, cargo: message.cargo) { end(id, .notSent(.connectionLost)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    /// What the watch passes on: reads, and the changes that TandemKit sends a pump of this model. Not a bolus's own
    /// messages, which only the watch sends (`give`), nor the ending of a pairing, which is the watch's.
    static func passes(_ message: any TandemMessages.Message, to model: TandemMessages.PumpModel?) -> Bool {
        guard message.signed else { return true }
        let key = MessageKey(message)
        if key == MessageKey(RemoteBgEntryRequest.self) { return message.operationRisk == .settings }
        return !bolusMessages.contains(key) && message.operationRisk != .destructive
            && SupportMatrix.isAllowedSignedWrite(message, on: model)
    }
    private static let bolusMessages: Set<MessageKey> = [
        MessageKey(BolusPermissionRequest.self), MessageKey(RemoteCarbEntryRequest.self),
        MessageKey(InitiateBolusRequest.self), MessageKey(BolusPermissionReleaseRequest.self),
        MessageKey(CancelBolusRequest.self)
    ]

    private func cancel(_ id: UInt32) {
        guard let one = asked[id] else { return }
        cancelled[id] = one.message
        end(id, .unknown(.cancelled))
    }

    private func end(_ id: UInt32, _ result: RequestResult) {
        guard let one = asked.removeValue(forKey: id) else { return }
        one.timer.cancel()
        one.continuation.resume(returning: result)
    }

    // MARK: Answers

    private func answered(_ m: fch_message, _ cargo: [UInt8]) {
        if let message = cancelled.removeValue(forKey: m.id) {
            tell(.cancelledRequestAnswered(RequestID(m.id), Self.result(m, cargo, to: message)))
        } else if let one = asked[m.id] {
            let result = Self.result(m, cargo, to: one.message)
            if case .reply = result { answers(one.message) }
            end(m.id, result)
        }
    }

    /// The pump answers this, which is worth as much through the watch as on a connection of this phone's own: what it
    /// has never answered waits while a bolus is followed.
    private func answers(_ message: any TandemMessages.Message) {
        let key = MessageKey(message)
        guard let identity, let unit = identity.unit,
            support.entry(for: key, unit: unit, model: identity.model, apiVersion: identity.apiVersion).status
                != .supported
        else { return }
        support.record(.supported, for: key, on: unit, note: "answered through the watch", at: Date())
        tell(.supportMatrixChanged(support))
    }

    /// In the order of pump/'s fp_outcome_kind and fp_why.
    static func result(
        _ m: fch_message, _ cargo: [UInt8], to message: any TandemMessages.Message
    ) -> RequestResult {
        switch m.outcome {
        case 0:
            guard message.props.responseOpCode.map({ $0 == m.opcode }) ?? true,
                let reply = reply(
                    opcode: m.opcode, cargo: cargo, on: message.characteristic,
                    pumpTime: m.has_pump_time ? m.pump_time : nil, unverified: m.unverified, to: message)
            else { return .unknown(.invalidReply) }
            return .reply(reply)
        case 1: return .pumpError(ErrorResponse(cargo: [message.opCode, m.error]))
        case 2: return .notSent(notSent(m.why))
        default: return .unknown(unknown(m.why))
        }
    }

    private static func notSent(_ why: UInt8) -> NotSentReason {
        switch why {
        case 2: return .signedWriteNotAllowed
        case 3: return .unsupported
        case 4: return .sittingOut
        case 5: return .probeStopped
        case 6: return .characteristicUnavailable
        case 8: return .cancelled
        case 9: return .connectionLost
        // Too much was waiting, or the pump wasn't ready.
        default: return .notReady
        }
    }

    private static func unknown(_ why: UInt8) -> UnknownReason {
        switch why {
        case 8: return .cancelled
        case 10: return .timedOut
        case 11: return .writeFailed
        case 12: return .invalidReply
        case 13: return .unverifiedError(.hmacMismatch)
        case 14: return .staleSignedReply
        default: return .connectionLost
        }
    }

    /// The reply as TandemKit reads one. The watch has checked its signature and left it off, so a signed one is given
    /// a stand-in, checked by a key that's only for it: whether the pump's own held is `unverified`.
    static func reply(
        opcode: UInt8, cargo: [UInt8], on channel: Characteristic, pumpTime: UInt32? = nil, unverified: Bool = false,
        to request: (any TandemMessages.Message)? = nil
    ) -> LinkReply? {
        let key = [UInt8](repeating: 1, count: 16)
        let time = pumpTime ?? 0
        func frame(signed: Bool) -> [UInt8] {
            var body = [opcode, 0, UInt8(truncatingIfNeeded: cargo.count + (signed ? 24 : 0))] + cargo
            if signed {
                body += (0..<4).map { UInt8(truncatingIfNeeded: time >> (8 * UInt32($0))) }
                body += Packetize.doHmacSha1(body, key: key)
            }
            return body + Bytes.calculateCRC16(body)
        }
        let signed = channel == .control || channel == .controlStream
        guard cargo.count + (signed ? 24 : 0) <= 255,
            let parsed = try? ResponseParser.parse(
                frame: frame(signed: signed), characteristic: channel, authenticationKey: signed ? key : [])
        else { return nil }
        // Two of its messages can have one number: then it's what was asked that says which this is.
        let shared = request.flatMap { type(of: $0) as? any SharedOpcodeRequest.Type }
        return LinkReply(
            characteristic: channel, txId: 0, message: shared?.ownReply(from: parsed.message) ?? parsed.message,
            signedPumpTime: unverified ? nil : pumpTime,
            unverifiedSignature: unverified)
    }

    /// In the order of pump/'s fp_channel.
    private static let channels: [Characteristic] = [
        .currentStatus, .qualifyingEvents, .historyLog, .authorization, .control, .controlStream
    ]
    private static func channel(_ number: UInt8) -> Characteristic? {
        Int(number) < channels.count ? channels[Int(number)] : nil
    }
    private static func number(_ channel: Characteristic) -> UInt8? {
        channel == .authorization ? nil : channels.firstIndex(of: channel).map(UInt8.init)
    }
}
