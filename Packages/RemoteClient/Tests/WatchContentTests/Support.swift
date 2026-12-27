import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import RemoteClient
@testable import WatchContent

let start = 1_800_000_000

/// A phone that says only what a test makes it say, and keeps what the watch sent.
@MainActor
final class ScriptedPhone: ClientTransport, ClientStore {
    private var handler: (@MainActor (ClientTransportEvent) -> Void)?
    private(set) var sent: [RemoteMessage] = []
    var connected = false { didSet { handler?(.connected(connected)) } }
    /// Messages are handed over and then fail.
    var loses = false
    private var data: Data?
    /// Whether each message arrived is told a moment after it is handed over, as WatchConnectivity tells it.
    private var pending: [() -> Void] = []
    /// The watch asked for the chart and hasn't been answered.
    private(set) var owesHistory = false

    func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) { self.handler = handler }
    func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard connected, case .message(let read) = RemoteMessage.receive(message) else { return false }
        sent.append(read)
        if case .poll(let poll) = read, poll.wantsHistory { owesHistory = true }
        let arrived = !loses
        pending.append { completion(arrived) }
        return true
    }
    func completeSends() {
        let all = pending
        pending = []
        for complete in all { complete() }
    }
    func answerHistory(_ now: Int) {
        guard owesHistory else { return }
        owesHistory = false
        say(.history(HistoryPayload(sentAt: now, points: [])))
    }
    func say(_ message: RemoteMessage) { handler?(.received(message.wire)) }
    /// Leaves it for the watch, as with its app closed.
    func leave(_ message: RemoteMessage) { handler?(.kept(message.wire)) }
    func loadRequest() -> Data? { data }
    func saveRequest(_ data: Data?) { self.data = data }
}

/// The watch's answer about its wearer: at once, or when the test gives it.
@MainActor
final class ScriptedWearer: WearerCheck {
    var isPossible = true
    /// `nil` waits for `answer`, as while the passcode is being entered.
    var says: Bool? = true
    private(set) var asked = 0
    private(set) var stopped = 0
    private var waiting: (@MainActor (Bool) -> Void)?

    func ask(_ answer: @escaping @MainActor (Bool) -> Void) {
        asked += 1
        if let says { answer(says) } else { waiting = answer }
    }
    func stop() { stopped += 1 }
    /// Even one asked for a dose since given up, which a real watch may still send.
    func answer(_ mayBolus: Bool) { waiting?(mayBolus) }
}

/// The flow on a watch in the hand, its clock moved by the test.
@MainActor
final class Watch {
    let phone = ScriptedPhone()
    let wearer = ScriptedWearer()
    let flow: WatchFlow
    var client: RemoteClient { flow.client }
    /// But the one a whole turn of the Crown gives, counted apart.
    private(set) var buzzes: [WatchFlow.Buzz] = []
    private(set) var confirms = 0
    private let clock = Clock()
    private final class Clock { var seconds = 0.0 }
    private final class Seen { var intro = true }
    private let seen = Seen()

    /// What the phone says; `status()` sends it.
    var mgdl = 100
    var glucoseAge = 60
    var caution: GlucoseCautionToken?
    var basal = BasalReading.active(milliunitsPerHour: 800)
    var block: BolusBlockToken?
    var active: ActiveBolus?
    var alerts: [AlertItem] = []
    var maxBolus = 25_000
    var offer: ExtendedBolusOffer?
    var noPumpScreen = false
    var reviewable = false
    var screens: [ScreenToken] = [.glance, .alerts, .history, .details]
    var opensOn = ScreenToken.glance
    var enabled = true
    var autoAccept = false
    var checksWearer = false

    init(introSeen: Bool = true, live: Bool = true) {
        seen.intro = introSeen
        let clock = clock
        let seen = seen
        let client = RemoteClient(transport: phone, store: phone, appVersion: "1") {
            ClientTime(wall: start + Int(clock.seconds), uptime: clock.seconds)
        }
        flow = WatchFlow(
            client: client, wearer: wearer, introSeen: { seen.intro }, sawIntro: { seen.intro = true })
        flow.onBuzz = { [weak self] in if $0 == .confirmed { self?.confirms += 1 } else { self?.buzzes.append($0) } }
        client.start()
        guard live else { return }
        phone.connected = true
        flow.looking(true)
        config()
        status()
        flow.tick()
    }

    var now: Int { start + Int(clock.seconds) }

    /// Time goes by with the phone answering every five seconds, unless it's quiet.
    func pass(_ seconds: Double, quiet: Bool = false) {
        var left = seconds
        while left > 0 {
            let step = min(1, left)
            clock.seconds += step
            left -= step
            phone.completeSends()
            if !quiet, Int(clock.seconds) % 5 == 0 { status() }
            flow.tick()
        }
    }

    /// Time the app wasn't running for.
    func sleep(_ seconds: Double) { clock.seconds += seconds }

    func config() {
        phone.say(
            .config(
                WatchConfig(
                    bolusEnabled: enabled, readOnly: false, defaultBolusMode: .carbs, unitsStepMilliunits: 50,
                    carbStepGrams: 5, screenOrder: screens, defaultScreen: opensOn, detailsOrder: [],
                    chartHours: [3, 6], complicationSlots: [], complicationLabels: false, glucoseUnit: .mgdl,
                    glucoseStaleMinutes: 6, iobStaleMinutes: 5, therapyStaleMinutes: 15, pumpStatusStaleMinutes: 15,
                    glucoseHideDelayMinutes: nil, glucoseIncludableMinutes: 15, plotFloorMgdl: 40,
                    plotCeilingMgdl: 400, autoAcceptCorrection: autoAccept, checkWearer: checksWearer)))
    }

    func status() {
        var payload = StatusPayload(
            sentAt: now, configRevision: client.config?.revision ?? "", pumpLink: .connected,
            glucose: Timed(
                GlucoseReading(mgdl: mgdl, trend: .flat, backup: false, caution: caution), at: now - glucoseAge),
            insulinOnBoardMilliunits: Timed(0, at: now), basal: Timed(basal, at: now),
            calculator: Timed(
                CalculatorSettings(
                    carbRatioMilligramsPerUnit: 10_000, correctionFactor: 40, targetMgdl: 110,
                    maxBolusMilliunits: maxBolus), at: now),
            bolusBlock: block, activeBolus: active, alerts: alerts)
        payload.extendedOffer = offer
        payload.noPumpScreen = noPumpScreen
        payload.unknownReviewable = reviewable
        phone.say(.status(payload))
        phone.answerHistory(now)
    }

    func outcome(
        _ outcome: OutcomeToken, message: String? = nil, confirm: [ConfirmationToken] = [], delivered: Int? = nil
    ) {
        phone.say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: client.sent?.id ?? "", outcome: outcome, requestedMilliunits: nil,
                    deliveredMilliunits: delivered, message: message, confirm: confirm, sentAt: now)))
        flow.tick()
    }

    var boluses: [BolusRequestPayload] { phone.sent.compactMap { if case .bolus(let p) = $0 { p } else { nil } } }
    var cancels: Int { phone.sent.filter { $0.kind == .cancel }.count }
    var answers: [AlertActionToken] {
        phone.sent.compactMap { if case .alertAction(let p) = $0 { p.action } else { nil } }
    }

    /// Food entered, in steps of 5 g.
    func enter(carbs: Int) { for _ in 0..<(carbs / 5) { flow.stepAmount(up: true) } }

    /// The Crown at rest, then one whole turn of it in tenths.
    func confirm() {
        pass(1)
        flow.crownRested()
        for tenth in 1...10 { flow.turnCrown(Double(tenth) / 10) }
    }

    /// A bolus of 3 U on its way.
    func send() {
        flow.pressStart()
        enter(carbs: 30)
        flow.goOn()
        if flow.step == .question { flow.answer(yes: false) }
        confirm()
    }
}

func alert(
    _ id: String, _ severity: SeverityToken = .warning, clear: Bool = false, _ actions: [AlertActionToken] = [],
    prefill: Int? = nil
) -> AlertItem {
    AlertItem(
        id: id, title: id, body: "", severity: severity, intent: .alert, dismissable: clear, actions: actions,
        prefillCarbs: prefill)
}
