import Foundation
import Observation
import RemoteProtocol
import faBolusCore

/// A remote's side of the link, run over a transport: takes what the phone sends, polls it, and sends what the
/// user asks. The app calls `tick` about once a second while `needsTicks`, and draws from what this holds.
@Observable @MainActor
public final class RemoteClient {
    public private(set) var status: ReceivedStatus?
    public private(set) var config: WatchConfig?
    public private(set) var contact = PhoneContact()
    public private(set) var alerts = MirroredAlerts()
    /// Readings for the chart, oldest first: the phone's history and what its statuses brought since.
    public private(set) var readings: [HistoryPayload.Point] = []
    /// The bolus being entered, the dose fixed for confirming, and the request sent.
    public private(set) var draft: DoseDraft?
    public private(set) var armed: ArmedDose?
    public private(set) var sent: SentBolus?
    public private(set) var review: OutcomeReview?
    public private(set) var cancel: CancelState?
    /// The moment everything shown is judged at, moved on by `tick`.
    public private(set) var now: ClientTime

    public enum CancelState: Sendable, Hashable {
        /// Handed over; the pump hasn't stopped yet, as far as this side has heard.
        case sent(ClientTime)
        /// It never went, or never reached the phone.
        case notSent
    }

    /// The status or the settings changed: what a surface outside the app shows is due again.
    @ObservationIgnored public var onStatus: () -> Void = {}
    /// The phone said where this side's request stands, and it moved.
    @ObservationIgnored public var onOutcome: () -> Void = {}
    /// New alerts the phone says should alert, to announce.
    @ObservationIgnored public var onAlerts: ([AlertItem]) -> Void = { _ in }

    @ObservationIgnored private let transport: any ClientTransport
    @ObservationIgnored private let store: any ClientStore
    @ObservationIgnored private let clock: () -> ClientTime
    @ObservationIgnored private let appVersion: String
    /// Someone is looking: the panel is open.
    @ObservationIgnored private var watched = false
    @ObservationIgnored private var wantsHistory = false
    /// Settings the phone left earlier, until the status left with them comes.
    @ObservationIgnored private var keptConfig: WatchConfig?
    @ObservationIgnored private var wantsFreshGlucose = false
    @ObservationIgnored private var userActed = false
    /// The settings' revision last asked for because this side held another.
    @ObservationIgnored private var askedForConfig: String?
    /// The phone's settings came and this app couldn't read them.
    public private(set) var configUnreadable = false
    /// The dose last sent, for confirming it again when the phone asks something.
    @ObservationIgnored private var lastArmed: ArmedDose?

    static let readingsSpan = 24 * 3600
    static let cancelShownSeconds = 180
    static let cancelSlowSeconds = 5

    public init(
        transport: any ClientTransport, store: any ClientStore, appVersion: String,
        clock: @escaping () -> ClientTime = ClientTime.system
    ) {
        self.transport = transport
        self.store = store
        self.appVersion = appVersion
        self.clock = clock
        now = clock()
        sent = store.loadRequest().flatMap { [now] in SentBolus(saved: $0, now: now) }
    }

    public func start() { transport.start { [weak self] in self?.handle($0) } }

    /// Another iPhone was paired, or this one forgotten: nothing the last one said, nor the request sent to it, is
    /// this one's.
    public func forgetPhone() {
        status = nil
        config = nil
        contact = PhoneContact()
        alerts = MirroredAlerts()
        readings = []
        endBolus()
        sent = nil
        review = nil
        cancel = nil
        lastArmed = nil
        askedForConfig = nil
        configUnreadable = false
        store.saveRequest(nil)
    }

    public var facts: ClientFacts { ClientFacts(status: status, config: config, now: now) }

    /// The same, judged at a later moment: for a screen the system draws ahead of time, or keeps showing while this side
    /// isn't running.
    public func facts(at date: Date) -> ClientFacts {
        let later = max(0, Int(date.timeIntervalSince(now.date)))
        return ClientFacts(
            status: status, config: config, now: ClientTime(wall: now.wall + later, uptime: now.uptime + Double(later)))
    }

    // MARK: Time

    /// A second matters now: someone is looking, or something asked is waiting for its answer. Otherwise a tick
    /// every half minute ages what the menu bar shows.
    public var needsTicks: Bool {
        watched || sent.map { $0.isGoing } ?? false || review?.asking != nil || cancel != nil
    }

    public func tick() {
        now = clock()
        alerts.refresh(now: now)
        if var request = sent, request.waited(now: now) { keep(request) } else { resend() }
        if review?.waited(now: now) != true, review?.resendDue(now: now) == true, let asking = review?.asking {
            ask(asking) { _ in }
        }
        if case .sent(let at) = cancel, !canCancel || now.seconds(since: at) > Self.cancelShownSeconds { cancel = nil }
        if contact.pollDue(watched: watched || needsTicks, now: now) { poll() }
    }

    private func resend() {
        guard var request = sent, request.resendDue(now: now) else { return }
        sent = request
        ask(.bolus(request.payload)) { _ in }
    }

    /// The panel opened or closed. Closing it drops a dose not yet sent, and a review with nothing left to wait for.
    public func panel(open: Bool) {
        watched = open
        now = clock()
        guard open else {
            if review?.asking == nil { endReview() }
            return endBolus()
        }
        acted()
        wantsHistory = true
        contact.pollSoon()
        tick()
    }

    /// The screen came on or went off with the app still in front, as a watch's does with every turn of the wrist. What is
    /// being entered stays; one confirmed for too long runs out by itself (`ArmedDose.lifetimeSeconds`).
    public func looking(_ on: Bool) {
        guard on != watched else { return }
        watched = on
        now = clock()
        guard on else { return }
        acted()
        if !contact.isLive(now: now) { wantsHistory = true }
        contact.pollSoon()
        tick()
    }

    /// The user acted on this remote on purpose; the next poll says so.
    public func acted() { userActed = true }

    private func poll() {
        let history = wantsHistory || contact.wantsProof
        let message = RemoteMessage.poll(
            PollPayload(
                configRevision: config?.revision, awaitingRequestId: sent.flatMap { $0.asks(now: now) ? $0.id : nil },
                wantsHistory: history, freshGlucose: wantsFreshGlucose, appVersion: appVersion, userActed: userActed,
                noScreenPump: true))
        guard transport.send(message.wire, completion: { [weak self] ok in if !ok { self?.contact.missed() } }) else {
            return contact.missed()
        }
        contact.pollSent(now: now)
        if history { contact.asked(now: now) }
        wantsFreshGlucose = false
        userActed = false
    }

    /// Asks the phone now rather than at the next poll. False when there's no connection to ask over.
    @discardableResult public func askNow() -> Bool {
        acted()
        contact.pollSoon()
        tick()
        return contact.connected
    }

    /// Sends a message the phone always answers.
    @discardableResult private func ask(
        _ message: RemoteMessage, completion: @escaping @MainActor (Bool) -> Void
    ) -> Bool {
        guard transport.send(message.wire, completion: completion) else { return false }
        contact.asked(now: now)
        return true
    }

    // MARK: From the phone

    private func handle(_ event: ClientTransportEvent) {
        now = clock()
        switch event {
        case .connected(let connected):
            contact.connectionChanged(connected)
            // The readings missed while apart, and at first the ones a change is worked out from.
            if connected {
                wantsHistory = true
                tick()
            }
        case .received(let wire): received(RemoteMessage.receive(wire), wire)
        case .kept(let wire):
            if case .message(let message) = RemoteMessage.receive(wire) { takeKept(message) }
        }
    }

    /// What the phone left earlier, shown until it answers. Its alerts are left out, since any may have gone and none is
    /// to be announced from it, and no bolus starts on it (`startBlock`).
    private func takeKept(_ message: RemoteMessage) {
        switch message {
        // Taken with the status that names it: a late one mustn't undo newer settings.
        case .config(let next):
            keptConfig = next
            return
        // Shown with the status it was left with.
        case .history(let history): return merge(history.points)
        case .status(var next):
            next.alerts = []
            if status == nil {
                status = ReceivedStatus(kept: next, at: now)
            } else if status?.acceptKept(next, at: now) != true {
                return
            }
            if let kept = keptConfig, kept.revision == next.configRevision, !contact.isLive(now: now) {
                config = kept
                configUnreadable = false
            }
            if let reading = next.glucose { merge([.init(at: reading.at, mgdl: reading.value.mgdl)]) }
        default: return
        }
        onStatus()
    }

    private func received(_ received: RemoteMessage.Received, _ wire: WireValue) {
        switch received {
        case .message(let message): take(message)
        case .legacy: contact.heardOtherVersion(.phoneTooOld)
        case .otherVersion: contact.heardOtherVersion(.remoteTooOld)
        case .malformed: configUnreadable = configUnreadable || RemoteMessage.isConfig(wire)
        case .unrecognized: break
        }
    }

    private func take(_ message: RemoteMessage) {
        switch message {
        case .status(let next):
            contact.heard(answers: true, now: now)
            take(next)
        case .config(let next):
            contact.heard(answers: false, now: now)
            config = next
            configUnreadable = false
            onStatus()
        case .history(let history):
            contact.heard(answers: true, now: now)
            contact.answered()
            wantsHistory = false
            merge(history.points)
        case .bolusOutcome(let outcome):
            contact.heard(answers: true, now: now)
            contact.answered()
            if var request = sent, request.apply(outcome, now: now) {
                keep(request)
                onOutcome()
            }
        case .dismissResult(let answer):
            contact.heard(answers: false, now: now)
            alerts.apply(answer, now: now)
        case .unknownReview(let answer):
            contact.heard(answers: true, now: now)
            contact.answered()
            _ = review?.apply(answer)
        case .clearUnknownResult(let answer):
            contact.heard(answers: true, now: now)
            contact.answered()
            _ = review?.apply(answer)
        case .incompatible: contact.heardOtherVersion(.remoteTooOld)
        // A remote's own kinds: not the phone's to send.
        case .poll, .bolus, .cancel, .dismiss, .alertAction, .reviewUnknown, .clearUnknown: break
        }
    }

    private func take(_ next: StatusPayload) {
        if status == nil {
            status = ReceivedStatus(next, at: now)
        } else if status?.accept(next, at: now) != true {
            return
        }
        if next.configRevision != config?.revision, next.configRevision != askedForConfig {
            // Once for each: settings this app can't read would otherwise be asked for again with every status.
            askedForConfig = next.configRevision
            contact.pollSoon()
        }
        if let reading = next.glucose { merge([.init(at: reading.at, mgdl: reading.value.mgdl)]) }
        if !canCancel { cancel = nil }
        onStatus()
        let fresh = alerts.update(next.alerts, now: now)
        if !fresh.isEmpty { onAlerts(fresh) }
    }

    /// A day of readings, each once. The phone may place one reading seconds apart each time it reads the pump's
    /// clock, and its history may hold the sensor's own time for it: the last word on it stands.
    private func merge(_ points: [HistoryPayload.Point]) {
        let held = readings.filter { reading in
            !points.contains { abs(TimeInterval($0.at - reading.at)) < PumpState.sameReadingSlack }
        }
        let all = (held + points).sorted { $0.at < $1.at }
        guard let newest = all.last?.at else { return }
        readings = all.filter { $0.at > newest - Self.readingsSpan }
    }

    private func keep(_ request: SentBolus) {
        sent = request
        store.saveRequest(request.isSettled ? nil : request.saved)
        if !request.isGoing, !canCancel { cancel = nil }
    }

    // MARK: Whether a bolus may start

    /// Why a bolus can't be started from here now; `nil` when one can. The phone checks every request again.
    public var startBlock: StartBlock? {
        switch contact.mismatch {
        case .phoneTooOld: return .phoneTooOld
        case .remoteTooOld: return .remoteTooOld
        case nil: break
        }
        guard contact.connected else { return .phoneNotConnected }
        if configUnreadable { return .remoteTooOld }
        guard contact.isLive(now: now), let status, !status.isKept, let config else { return .phoneNotAnswering }
        let payload = status.payload
        if !config.bolusEnabled { return .off }
        if config.readOnly { return .readOnly }
        if contact.isOneWay(now: now) { return .phoneCantHear }
        // This remote's own extended bolus in its later part doesn't hold a bolus the phone allows beside it.
        if let sent, sent.isGoing, !(sent.isExtendedDelivering && payload.bolusBlock == nil) { return .requestGoing }
        return payload.bolusBlock.map(StartBlock.phone)
    }

    /// An unknown outcome is all that blocks a bolus, and it may be reviewed and cleared from here.
    public var reviewOffered: Bool {
        startBlock == .phone(.outcomeUnknown) && status?.payload.unknownReviewable == true
    }

    // MARK: Bolus

    /// Opens a bolus entry, from an alert's suggestion when it has one. The phone reads the CGM afresh for it.
    public func beginBolus(from alert: AlertItem? = nil) {
        guard startBlock == nil else { return }
        acted()
        forgetSettled()
        endReview()
        var next = DoseDraft(config: config)
        if let alert { next.prefill(alert, facts) }
        draft = next
        armed = nil
        wantsFreshGlucose = true
        contact.pollSoon()
        tick()
    }

    public func edit(_ change: (inout DoseDraft, ClientFacts) -> Void) {
        guard var next = draft else { return }
        change(&next, facts)
        draft = next
        armed = nil
    }

    /// Fixes the dose for confirming. False when it isn't ready or a bolus can't start.
    @discardableResult public func arm() -> Bool {
        now = clock()
        armed = startBlock == nil ? draft?.arm(facts) : nil
        return armed != nil
    }

    @discardableResult public func extend(_ choice: ExtendedBolus.Choice?) -> Bool {
        now = clock()
        return armed?.extend(choice, facts) ?? false
    }

    public func disarm() { armed = nil }

    /// Why the dose being confirmed can't go now, checked as it is drawn and again when it is sent.
    public var armBlock: ArmedDose.Block? { armed?.block(facts, start: startBlock) }

    /// How long the dose can still be confirmed.
    public var confirmSecondsLeft: Int {
        armed.map { max(0, ArmedDose.lifetimeSeconds - now.seconds(since: $0.armedAt)) } ?? 0
    }

    public func endBolus() {
        draft = nil
        armed = nil
    }

    /// Sends the confirmed dose, once. False, with nothing sent, when it no longer holds, or came up only just now: one
    /// click confirms it, so the second click of a double-click on what led here, or one of a hurried run of clicks on
    /// Cancel, must not.
    @discardableResult public func deliver() -> Bool {
        now = clock()
        guard let dose = armed, armBlock == nil, let status,
            now.uptime - dose.armedAt.uptime >= ArmedDose.settleSeconds
        else { return false }
        // The entry goes with it: the next bolus is entered again, and this one shows as sent.
        endBolus()
        lastArmed = dose
        cancel = nil
        let request = SentBolus(
            dose.payload(id: UUID().uuidString, sentAt: status.phoneNow(now)), milliunits: dose.milliunits, now: now)
        // Saved before it goes: a remote that dies now still asks what became of it.
        keep(request)
        if !ask(.bolus(request.payload), completion: { _ in }), var unsent = sent {
            unsent.notSent(now: now)
            keep(unsent)
        }
        return true
    }

    /// The phone asked something about the dose just refused, and the user goes on: the same dose is fixed again
    /// for a new confirmation, naming what was asked. False when it can't be.
    @discardableResult public func goOn() -> Bool {
        now = clock()
        guard let request = sent, request.isConfirmable(now), let last = lastArmed else { return false }
        armed = last.again(confirming: request.confirm, now: now)
        forgetSettled()
        return true
    }

    /// Lets go of a request that has ended, once the user has seen it.
    public func forgetSettled() {
        guard let request = sent, !request.isGoing else { return }
        // One still unknown or unanswered stays: the phone may yet say what became of it.
        if request.isSettled { sent = nil }
    }

    // MARK: Cancel

    /// A bolus may be stopped from here: one the pump is delivering, whoever started it, or this remote's own that
    /// may be about to start. On a pump with no screen, also whenever the phone holds a new bolus for one that may
    /// be going, since nothing else could stop it.
    public var canCancel: Bool {
        guard let payload = status?.payload else { return sent?.isGoing ?? false }
        if payload.activeBolus != nil || payload.laterPart != nil || sent?.isGoing == true { return true }
        guard payload.noPumpScreen else { return false }
        return [.bolusInProgress, .outcomeUnknown, .deliveryLocked].contains(payload.bolusBlock)
    }

    /// Never gated and never asked about. It names this remote's request only while that is going: named, the phone
    /// aims at that bolus alone.
    /// - Parameter clicks: which click of a run this is, as the system counts them. Cancel comes up where Confirm was, so
    ///   the rest of a double-click on Confirm isn't one to cancel; a click of its own always is.
    public func cancelBolus(clicks: Int = 1) {
        now = clock()
        if clicks > 1, cancel == nil, let sent, sent.isGoing, sent.isJustSent(now) { return }
        acted()
        armed = nil
        let going = sent.flatMap { $0.isGoing ? $0.id : nil }
        if var request = sent, request.isGoing {
            request.cancel()
            keep(request)
        }
        let message = RemoteMessage.cancel(CancelPayload(requestId: UUID().uuidString, bolusRequestId: going))
        let at = now
        let handed = transport.send(message.wire) { [weak self] ok in
            guard let self, !ok, self.cancel == .sent(at) else { return }
            self.cancel = .notSent
        }
        cancel = handed ? .sent(at) : .notSent
    }

    /// The cancel has gone, and the bolus still shows going after a few seconds.
    public var cancelIsSlow: Bool {
        guard case .sent(let at) = cancel else { return false }
        return now.seconds(since: at) >= Self.cancelSlowSeconds
    }

    // MARK: The unknown outcome

    public func beginReview() {
        guard reviewOffered else { return }
        acted()
        let next = OutcomeReview(id: UUID().uuidString, now: now)
        review = next
        if let asking = next.asking, !ask(asking, completion: { _ in }) { review?.notSent() }
    }

    public func clearReviewed() {
        guard review?.clear(id: UUID().uuidString, facts) == true, let asking = review?.asking else { return }
        if !ask(asking, completion: { _ in }) { review?.notSent() }
    }

    public func endReview() { review = nil }

    // MARK: Alerts

    /// Asks the phone to clear a pump alert on the pump.
    public func clear(_ alert: AlertItem) {
        guard alert.dismissable else { return }
        let id = UUID().uuidString
        send(.dismiss(DismissPayload(requestId: id, alertId: alert.id)), for: alert, id: id)
    }

    /// Answers one of the actions the phone offers on an alert. None doses.
    /// - Parameter opensEntry: Bolus opens an entry too; not when it goes back to one the user has begun.
    public func answer(_ alert: AlertItem, _ action: AlertActionToken, opensEntry: Bool = true) {
        guard alert.actions.contains(action) else { return }
        let id = UUID().uuidString
        send(.alertAction(AlertActionPayload(requestId: id, alertId: alert.id, action: action)), for: alert, id: id)
        if action == .bolus, opensEntry { beginBolus(from: alert) }
    }

    private func send(_ message: RemoteMessage, for alert: AlertItem, id: String) {
        acted()
        alerts.sending(alert.id, requestId: id)
        // A clear is answered by the phone. An action isn't: that it arrived is all there is to say.
        let answered = if case .dismiss = message { true } else { false }
        let handed = transport.send(message.wire) { [weak self] ok in
            if !ok { self?.alerts.failed(id) } else if !answered { self?.alerts.arrived(id) }
        }
        if !handed { alerts.failed(id) }
    }
}

extension RemoteMessage {
    /// Whether a message that didn't read was the phone's settings.
    static func isConfig(_ wire: WireValue) -> Bool {
        guard case .object(let message) = wire else { return false }
        return message["kind"] == .string(Kind.config.rawValue)
    }
}
