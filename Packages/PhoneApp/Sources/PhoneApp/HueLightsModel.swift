import Alerts
import Foundation
import HueLights
import Observation
import faBolusCore

/// The Hue lights as the settings screen sees them: pairing, the choices, and how the bridge is doing. The
/// lights are informational only. They read what the phone already shows and are told it without the app
/// waiting on them, so a bridge that is slow or gone delays nothing else.
@Observable @MainActor
public final class HueLightsModel {
    public enum Pairing: Sendable, Hashable {
        case idle
        /// Asking the bridge every couple of seconds until this time, for its link button to be pressed.
        case waitingForButton(host: String, until: Date)
        case failed(String)
    }

    public var settings: HueSettings {
        didSet {
            guard settings != oldValue else { return }
            store.saveSettings(settings)
            inputs.yield(.settings(settings))
        }
    }

    public private(set) var bridge: HueBridgeConfig?
    public private(set) var status = HueStatus(link: .notPaired, look: .release, night: false)
    public private(set) var discovered: [DiscoveredBridge] = []
    public private(set) var searching = false
    public private(set) var pairing: Pairing = .idle
    /// The lights, rooms and zones the bridge offers, once loaded.
    public private(set) var available: [HueTarget] = []
    public private(set) var availableError: String?
    public private(set) var focusAsksForNight: Bool

    @ObservationIgnored let store: HueStore
    @ObservationIgnored let controller: HueController
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var lastInputs:
        (glucose: Observed<PumpGlucose>?, freshness: FreshnessThresholds, alerts: [HueAlertInput])?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// The debug mock's made-up glucose and alerts must never reach the user's real lights.
    @ObservationIgnored let disabled: Bool
    /// Everything the controller is told goes through one stream, in order: a stale reading sent after a
    /// fresh one can't overtake it, nor an old setting a newer one.
    @ObservationIgnored private let inputs: AsyncStream<Input>.Continuation

    enum Input: Sendable {
        case settings(HueSettings)
        case conditions(HueConditions)
        case bridge(HueBridgeConfig?, key: String?)
        /// Put the lights back, then drop the bridge.
        case forget
    }

    /// How long faBolus keeps asking after the user starts pairing. The bridge accepts a new app for about
    /// 30 seconds after its button is pressed.
    static let pairingWindow: TimeInterval = 35

    public init(
        store: HueStore, controller: HueController? = nil, disabled: Bool = false,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.disabled = disabled
        self.controller = controller ?? HueController(store: store, clock: clock)
        self.clock = clock
        settings = store.loadSettings()
        bridge = store.loadBridge()
        focusAsksForNight = store.focusAsksForNight
        let (stream, continuation) = AsyncStream<Input>.makeStream()
        inputs = continuation
        let controller = self.controller
        Task {
            for await input in stream {
                switch input {
                case .settings(let settings): await controller.setSettings(settings)
                case .conditions(let conditions): await controller.setConditions(conditions)
                case .bridge(let bridge, let key): await controller.setBridge(bridge, key: key)
                case .forget:
                    _ = await controller.releaseAll()
                    await controller.setBridge(nil, key: nil)
                }
            }
        }
        inputs.yield(.settings(settings))
    }

    /// Starts following the controller and the Focus filter. Called once at launch.
    func start() {
        guard !started, !disabled else { return }
        started = true
        let controller = self.controller
        let key = bridge == nil ? nil : store.loadKey()
        inputs.yield(.bridge(key == nil ? nil : bridge, key: key))
        tasks.append(
            Task { [weak self] in
                for await status in await controller.statuses() { self?.status = status }
            })
        tasks.append(
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: HueFocus.changed) {
                    self?.focusChanged()
                }
            })
    }

    func stop() {
        for task in tasks { task.cancel() }
        tasks = []
        pairingTask?.cancel()
        inputs.finish()
    }

    /// The phone's current glucose and showing alerts. Returns at once; the controller acts on its own.
    func conditionsChanged(glucose: Observed<PumpGlucose>?, freshness: FreshnessThresholds, alerts: [ActiveAlert]) {
        guard !disabled else { return }
        let inputs = alerts.map { HueAlertInput(category: $0.category, pumpAlert: $0.pumpAlert) }
        lastInputs = (glucose, freshness, inputs)
        sendConditions()
    }

    private func sendConditions() {
        guard let lastInputs else { return }
        let conditions = HueConditions(
            glucose: lastInputs.glucose, freshness: lastInputs.freshness, alerts: lastInputs.alerts,
            focusAsksForNight: focusAsksForNight, now: clock())
        inputs.yield(.conditions(conditions))
    }

    private func focusChanged() {
        let value = store.focusAsksForNight
        guard value != focusAsksForNight else { return }
        focusAsksForNight = value
        sendConditions()
    }

    // MARK: Bridge

    /// Looks for bridges on the local network.
    public func discover() async {
        guard !searching else { return }
        searching = true
        discovered = await HueDiscovery.browse()
        searching = false
    }

    /// Pairs with the bridge at `host`, asking until the user presses its link button or the window ends.
    public func pair(host: String) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        guard !disabled else {
            pairing = .failed("Hue lights are off while the mock pump runs.")
            return
        }
        pairingTask?.cancel()
        let until = clock().addingTimeInterval(Self.pairingWindow)
        pairing = .waitingForButton(host: host, until: until)
        pairingTask = Task { [weak self] in
            while !Task.isCancelled {
                let outcome: HuePairing.Outcome
                do throws(HueFailure) {
                    outcome = try await HuePairing.pair(host: host)
                } catch {
                    // A cancel interrupts the request; it isn't a failure to report.
                    if !Task.isCancelled { self?.pairing = .failed(error.message) }
                    return
                }
                guard let self else { return }
                switch outcome {
                case .paired(let bridge, let key):
                    await self.adopt(bridge, key: key)
                    return
                case .pressLinkButton:
                    guard self.clock() < until else {
                        self.pairing = .failed(
                            "The bridge's link button wasn't pressed in time. Press it, then pair again.")
                        return
                    }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    public func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        pairing = .idle
    }

    private func adopt(_ bridge: HueBridgeConfig, key: String) async {
        do {
            try store.saveBridge(bridge, key: key)
        } catch {
            pairing = .failed("The key couldn't be saved to the Keychain.")
            return
        }
        self.bridge = bridge
        pairing = .idle
        inputs.yield(.bridge(bridge, key: key))
        await loadTargets()
    }

    /// Puts the lights back as they were (when the bridge can be reached), then forgets the bridge and its key.
    public func forget() {
        inputs.yield(.forget)
        try? store.saveBridge(nil, key: nil)
        bridge = nil
        available = []
        var cleared = settings
        cleared.targets = []
        settings = cleared
    }

    /// Reads the bridge's lights, rooms and zones for the picker.
    public func loadTargets() async {
        guard let bridge, let key = store.loadKey() else { return }
        do throws(HueFailure) {
            available = try await HueHTTPClient(bridge: bridge, key: key).inventory().targets
            availableError = nil
        } catch {
            availableError = error.message
        }
    }

    public func isChosen(_ target: HueTarget) -> Bool { settings.targets.contains { $0.id == target.id } }

    public func setChosen(_ target: HueTarget, _ chosen: Bool) {
        var next = settings
        next.targets.removeAll { $0.id == target.id }
        if chosen { next.targets.append(target) }
        settings = next
    }
}
