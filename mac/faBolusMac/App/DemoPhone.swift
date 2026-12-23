#if DEBUG
import Foundation
import RemoteClient
import RemoteProtocol
import faBolusCore

/// A pretend iPhone, for looking at and clicking through the app: no Bluetooth, no Keychain and no pump. Used by a
/// Debug build opened with `--demo`, or by a copy whose bundle ID ends in `.demo`, which can never be the real app.
@MainActor
final class DemoPhone: ClientTransport {
    static let isOn =
        CommandLine.arguments.contains("--demo") || Bundle.main.bundleIdentifier?.hasSuffix(".demo") == true

    private var handler: (@MainActor (ClientTransportEvent) -> Void)?
    private var bolus: (request: BolusRequestPayload, milliunits: Int, startedAt: Int, stage: OutcomeToken)?
    private var last = (milliunits: 2000, at: DemoPhone.now - 5400)
    private var insulin = 1250
    private var alerts = [
        AlertItem(
            id: "meal", title: "Possible missed meal", body: "Glucose is rising as it does after a meal.",
            severity: .warning, intent: .quiet, dismissable: false, actions: [.bolus, .dismiss], prefillCarbs: 40),
        AlertItem(
            id: "low-insulin", title: "Low insulin", body: "Less than 20 units are left in the cartridge.",
            severity: .info, intent: .quiet, dismissable: true)
    ]

    private static var now: Int { Int(Date().timeIntervalSince1970) }
    /// A slow wave, so the chart and the trend have something to show.
    private static func glucose(_ at: Int) -> Int {
        150 + Int(48 * sin(Double(at) / 4100) + 14 * sin(Double(at) / 1300))
    }

    func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) {
        self.handler = handler
        after(0.3) { $0.handler?(.connected(true)) }
    }

    func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard case .message(let message) = RemoteMessage.receive(message) else { return false }
        after(0.2) { phone in
            completion(true)
            phone.answer(message)
        }
        return true
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor (DemoPhone) -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if let self { body(self) }
        }
    }

    private func say(_ message: RemoteMessage) { handler?(.received(message.wire)) }

    private func answer(_ message: RemoteMessage) {
        switch message {
        case .poll(let poll):
            if poll.configRevision != Self.config.revision { say(.config(Self.config)) }
            if poll.wantsHistory { sendHistory() }
            if let bolus, poll.awaitingRequestId == bolus.request.requestId { sendOutcome(bolus.stage) }
            sendStatus()
        case .bolus(let request): take(request)
        case .cancel:
            guard let going = bolus, !going.stage.isFinal else { return }
            end(.stopped, delivered: going.milliunits / 3)
        case .dismiss(let ask):
            alerts.removeAll { $0.id == ask.alertId }
            say(.dismissResult(DismissResultPayload(requestId: ask.requestId, alertId: ask.alertId, result: .cleared)))
            sendStatus()
        case .alertAction(let ask):
            alerts.removeAll { $0.id == ask.alertId }
            sendStatus()
        default: break
        }
    }

    private func take(_ request: BolusRequestPayload) {
        // A resend of the one it has: said again, never given twice.
        if let bolus, bolus.request.requestId == request.requestId { return sendOutcome(bolus.stage) }
        let milliunits: Int
        switch request.amount {
        case .units(let units): milliunits = units
        case .calculator(_, let estimate), .insulinCalculator(_, let estimate): milliunits = estimate
        }
        bolus = (request, milliunits, Self.now, .received)
        // Over 10 U it asks first, as the phone does about the hourly maximum.
        if milliunits > 10_000, request.confirmed.isEmpty {
            bolus?.stage = .failed
            return sendOutcome(.failed, message: "This is over the pump's hourly maximum.", confirm: [.maxHourlyBolus])
        }
        sendOutcome(.received)
        after(1.5) { $0.move(request.requestId, to: .delivering) }
        after(16) { phone in
            guard phone.bolus?.request.requestId == request.requestId, phone.bolus?.stage == .delivering else { return }
            phone.end(.delivered, delivered: milliunits)
        }
    }

    private func move(_ id: String, to stage: OutcomeToken) {
        guard bolus?.request.requestId == id, bolus?.stage.isFinal == false else { return }
        bolus?.stage = stage
        bolus?.startedAt = Self.now
        sendOutcome(stage)
        sendStatus()
    }

    private func end(_ stage: OutcomeToken, delivered: Int) {
        bolus?.stage = stage
        insulin += delivered
        last = (delivered, Self.now)
        sendOutcome(stage, delivered: delivered)
        sendStatus()
    }

    private func sendOutcome(
        _ stage: OutcomeToken, delivered: Int? = nil, message: String? = nil, confirm: [ConfirmationToken] = []
    ) {
        guard let bolus else { return }
        say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: bolus.request.requestId, outcome: stage, requestedMilliunits: bolus.milliunits,
                    deliveredMilliunits: delivered, message: message, confirm: confirm, sentAt: Self.now)))
    }

    private func sendHistory() {
        let now = Self.now
        let points = stride(from: now - 12 * 3600, through: now - 60, by: 300).map {
            HistoryPayload.Point(at: $0, mgdl: Self.glucose($0))
        }
        say(.history(HistoryPayload(sentAt: now, points: points)))
    }

    private func sendStatus() {
        let now = Self.now
        let read = now - 60
        let going = bolus.flatMap { $0.stage == .delivering ? $0 : nil }
        let change = Self.glucose(read) - Self.glucose(read - 300)
        say(
            .status(
                StatusPayload(
                    sentAt: now, configRevision: Self.config.revision, pumpLink: .connected,
                    glucose: Timed(
                        GlucoseReading(
                            mgdl: Self.glucose(read), trend: change > 5 ? .rising : change < -5 ? .falling : .flat,
                            backup: false), at: read),
                    insulinOnBoardMilliunits: Timed(insulin, at: read),
                    reservoirMilliunits: Timed(118_900, at: read),
                    battery: Timed(BatteryReading(percent: 80, charging: false), at: read),
                    basal: Timed(.active(milliunitsPerHour: 850), at: read),
                    lastBolusMilliunits: Timed(last.milliunits, at: last.at),
                    calculator: Timed(
                        CalculatorSettings(
                            carbRatioMilligramsPerUnit: 7500, correctionFactor: 40, targetMgdl: 110,
                            maxBolusMilliunits: 25_000), at: read),
                    bolusBlock: bolus.map { !$0.stage.isFinal } == true ? .bolusInProgress : nil,
                    activeBolus: going.map {
                        ActiveBolus(
                            requestedMilliunits: $0.milliunits, deliveredMilliunits: nil, startedAt: $0.startedAt)
                    }, alerts: alerts)))
    }

    private static let config = WatchConfig(
        bolusEnabled: true, readOnly: false, defaultBolusMode: .carbs, unitsStepMilliunits: 50, carbStepGrams: 5,
        screenOrder: [.glance], defaultScreen: .glance, detailsOrder: [], chartHours: [3], complicationSlots: [],
        complicationLabels: false, glucoseUnit: .mgdl, glucoseStaleMinutes: 6, iobStaleMinutes: 5,
        therapyStaleMinutes: 15, pumpStatusStaleMinutes: 15, glucoseHideDelayMinutes: nil,
        glucoseIncludableMinutes: 15, plotFloorMgdl: 40, plotCeilingMgdl: 400)
}

/// Holds nothing past the run, so a demo never reads or changes the real app's pairing.
final class DemoSecrets: SecretStore, @unchecked Sendable {
    func secret(for account: String) -> String? { nil }
    func setSecret(_ value: String?, for account: String) throws {}
}

@MainActor
final class DemoRequests: ClientStore {
    func loadRequest() -> Data? { nil }
    func saveRequest(_ data: Data?) {}
}
#endif
