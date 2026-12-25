import Foundation
import RemoteClient
import RemoteProtocol
import WatchContent

/// Stands in for the connection to the iPhone: takes what the watch sends, and says what a screen needs said.
@MainActor
final class ScriptedPhone: ClientTransport, ClientStore {
    private var handler: (@MainActor (ClientTransportEvent) -> Void)?
    private(set) var sent: [RemoteMessage] = []
    private(set) var connected = false

    func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) { self.handler = handler }

    func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard connected, case .message(let read) = RemoteMessage.receive(message) else { return false }
        sent.append(read)
        Task { completion(true) }
        return true
    }

    func connect(_ on: Bool) {
        connected = on
        handler?(.connected(on))
    }

    func say(_ message: RemoteMessage, kept: Bool = false) {
        handler?(kept ? .kept(message.wire) : .received(message.wire))
    }

    func loadRequest() -> Data? { nil }
    func saveRequest(_ data: Data?) {}
}

/// A simulator has no wrist: what the watch says of its wearer is the script's.
@MainActor
final class ScriptedWearer: WearerCheck {
    var isPossible = true
    /// `nil` never answers, as while the passcode is being entered.
    var says: Bool? = true
    func ask(_ answer: @escaping @MainActor (Bool) -> Void) { if let says { answer(says) } }
    func stop() {}
}

/// The watch app's flow over that phone, and what the phone says. The clock is the system's, so ages are given as seconds
/// before now.
@MainActor
final class Script {
    let phone = ScriptedPhone()
    let wearer = ScriptedWearer()
    let flow: WatchFlow
    var client: RemoteClient { flow.client }

    var mgdl: Int? = 124
    var trend = TrendToken.flat
    var age = 60
    var alerts: [AlertItem] = []
    var active: ActiveBolus?
    var block: BolusBlockToken?
    var basal = BasalReading.active(milliunitsPerHour: 850)
    var offer: ExtendedBolusOffer?
    var noPumpScreen = false
    var reviewable = false
    var bolusEnabled = true
    var readOnly = false
    var mode = BolusModeToken.carbs
    var checksWearer = false
    var screens: [ScreenToken] = [.glance, .alerts, .history, .details]
    private var ticker: Task<Void, Never>?

    init(introSeen: Bool = true) {
        let client = RemoteClient(transport: phone, store: phone, appVersion: Bundle.main.appVersion)
        flow = WatchFlow(client: client, wearer: wearer, introSeen: { introSeen }, sawIntro: {})
        client.start()
    }

    static var now: Int { Int(Date().timeIntervalSince1970) }

    /// The phone answers now, and again every few seconds, as it does while the app is open.
    func live() {
        phone.connect(true)
        flow.looking(true)
        hear()
        flow.tick()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.hear()
                self?.flow.tick()
            }
        }
    }

    /// From here on nothing comes from the phone.
    func quiet(connected: Bool = false) {
        ticker?.cancel()
        phone.connect(connected)
        flow.tick()
    }

    /// The watch read this from Dexcom Share itself.
    func ownReading(_ mgdl: Int, age: TimeInterval) {
        let at = Date().addingTimeInterval(-age)
        flow.ownReading = OwnReading(mgdl: mgdl, trend: .rising, measuredAt: at, receivedAt: at)
    }

    func hear(kept: Bool = false) {
        let config = WatchConfig(
            bolusEnabled: bolusEnabled, readOnly: readOnly, defaultBolusMode: mode, unitsStepMilliunits: 50,
            carbStepGrams: 5, screenOrder: screens, defaultScreen: screens[0],
            detailsOrder: DetailToken.allCases, chartHours: [3, 6, 12, 24], complicationSlots: [],
            complicationLabels: false, glucoseUnit: .mgdl, glucoseStaleMinutes: 6, iobStaleMinutes: 5,
            therapyStaleMinutes: 15, pumpStatusStaleMinutes: 15, glucoseHideDelayMinutes: 30,
            glucoseIncludableMinutes: 15, plotFloorMgdl: 40, plotCeilingMgdl: 400, checkWearer: checksWearer)
        let now = Self.now
        phone.say(.config(config), kept: kept)
        phone.say(
            .status(
                StatusPayload(
                    sentAt: now, configRevision: config.revision, pumpLink: .connected,
                    glucose: mgdl.map { Timed(GlucoseReading(mgdl: $0, trend: trend, backup: false), at: now - age) },
                    insulinOnBoardMilliunits: Timed(1250, at: now - 30),
                    reservoirMilliunits: Timed(118_900, at: now - 30),
                    battery: Timed(BatteryReading(percent: 80, charging: false), at: now - 30),
                    basal: Timed(basal, at: now - 30), lastBolusMilliunits: Timed(2000, at: now - 1800),
                    calculator: Timed(
                        CalculatorSettings(
                            carbRatioMilligramsPerUnit: 7500, correctionFactor: 40, targetMgdl: 110,
                            maxBolusMilliunits: 25_000), at: now - 30),
                    bolusBlock: bolusEnabled ? block : .watchBolusOff, activeBolus: active, alerts: alerts,
                    extendedOffer: offer, unknownReviewable: reviewable, noPumpScreen: noPumpScreen)), kept: kept)
    }

    func history() {
        let now = Self.now
        let points = stride(from: now - 24 * 3600, through: now - 60, by: 600).filter { ($0 / 600) % 40 > 3 }.map {
            at in
            HistoryPayload.Point(at: at, mgdl: 150 + Int(115 * sin(Double(at) / 5000)))
        }
        phone.say(.history(HistoryPayload(sentAt: now, points: points)))
    }

    /// An amount entered, a step at a time.
    func enter(_ steps: Int) { for _ in 0..<steps { flow.stepAmount(up: true) } }

    /// 1, 2, 3, slowly enough to have been read.
    func confirm() async {
        try? await Task.sleep(for: .seconds(ArmedDose.settleSeconds + 0.1))
        flow.crownRested()
        flow.turnCrown(1)
    }

    /// Keeps the Crown part way round.
    func turnPartly() async {
        try? await Task.sleep(for: .seconds(ArmedDose.settleSeconds + 0.3))
        flow.crownRested()
        while !Task.isCancelled {
            flow.turnCrown(0.6)
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func outcome(
        _ outcome: OutcomeToken, _ message: String? = nil, asks: [ConfirmationToken] = [], delivered: Int? = nil
    ) {
        guard let sent = client.sent else { return }
        phone.say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: sent.id, outcome: outcome, requestedMilliunits: sent.requestedMilliunits,
                    deliveredMilliunits: delivered, message: message, confirm: asks, sentAt: Self.now)))
        flow.tick()
    }

    func review() {
        let asked = phone.sent.compactMap { if case .reviewUnknown(let ask) = $0 { ask.requestId } else { nil } }.last
        guard let asked else { return }
        let now = Self.now
        phone.say(
            .unknownReview(
                UnknownReviewPayload(
                    requestId: asked,
                    answer: .review(
                        .init(
                            readAt: now - 5, outcomes: [.init(requestedMilliunits: 4500, at: now - 900)],
                            lastBolus: .init(requestedMilliunits: 2000, deliveredMilliunits: 2000, at: now - 7200),
                            insulinOnBoardMilliunits: 1250)), sentAt: now)))
    }

    static func alert(
        _ id: String, _ title: String, _ severity: SeverityToken, clear: Bool = false,
        _ actions: [AlertActionToken] = [],
        body: String
    ) -> AlertItem {
        AlertItem(
            id: id, title: title, body: body, severity: severity, intent: .alert, dismissable: clear, actions: actions,
            prefillCarbs: nil)
    }
}
