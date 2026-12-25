import AppKit
import MacContent
import Observation
import PeerLink
import PhonePeripheral
import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI

/// The app's parts, joined: the link to the iPhone, the client that speaks over it, the settings and the clock that
/// ages what is shown.
@Observable @MainActor
final class MacModel {
    enum Tab: String, CaseIterable { case now = "Now", alerts = "Alerts", chart = "Chart", details = "Details" }

    let settings: MacSettings
    let link: PhonePeripheral
    let client: RemoteClient
    var tab = Tab.now
    @ObservationIgnored var openPanel: (Tab?) -> Void = { _ in }
    let notifier = AlertNotifier()
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    @ObservationIgnored private var settingsWindow: SettingsWindow?

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"

    /// `transport` and `store` are the link's own and the app's defaults, except in a test.
    init(
        settings: MacSettings = MacSettings(), link: PhonePeripheral = PhonePeripheral(),
        transport: (any ClientTransport)? = nil, store: any ClientStore = RequestStore()
    ) {
        self.settings = settings
        self.link = link
        client = RemoteClient(transport: transport ?? link, store: store, appVersion: Self.version)
    }

    /// The app's own model; a demo's has a pretend iPhone and touches neither Bluetooth nor the Keychain.
    static func launched() -> MacModel {
        #if DEBUG
        if DemoPhone.isOn {
            let demo = MacModel(
                link: PhonePeripheral(store: PairedPeerStore(secrets: DemoSecrets())), transport: DemoPhone(),
                store: DemoRequests())
            demo.isDemo = true
            return demo
        }
        #endif
        return MacModel()
    }

    @ObservationIgnored private var isDemo = false
    var isPaired: Bool { isDemo || link.peer != nil }

    func start() {
        link.onPeerChanged = { [weak self] in
            self?.client.forgetPhone()
            self?.notifier.withdrawAll()
            self?.askToNotify()
        }
        client.onAlerts = { [weak self] alerts in
            guard let self, self.settings.notifiesAlerts else { return }
            self.notifier.post(alerts)
        }
        notifier.opened = { [weak self] in self?.openPanel(.alerts) }
        notifier.start()
        client.start()
        askToNotify()
        // Out of App Nap, which holds back the timers of an app with no window: a reading has to turn old on time in
        // the menu bar. The Mac still sleeps when it would.
        awake = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Marks old glucose in the menu bar on time")
        tick()
        // What was current when the Mac slept is as old as the sleep: judged again before anyone reads it.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    /// Asked with an iPhone paired, not with the first alert, which would then wait for the answer.
    func askToNotify() {
        guard link.peer != nil, settings.notifiesAlerts else { return }
        notifier.ask()
    }

    /// Moves the clock on, and sets when it moves next: in a second while a second matters, otherwise in half a
    /// minute, which ages the menu bar's values.
    private func tick() {
        client.tick()
        let open = Set(client.alerts.items.map(\.id))
        notifier.keepOnly(open)
        // One that goes and comes back is new again.
        closedAlerts.formIntersection(open)
        ticker?.invalidate()
        let wait: TimeInterval = client.needsTicks ? 1 : 30
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = wait / 5
        // In the common modes, so it goes on while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// What the panel has on it.
    enum Shown {
        case review(OutcomeReview), bolus, tab(Tab)
    }

    var shown: Shown {
        guard tab == .now else { return .tab(tab) }
        if let review = client.review { return .review(review) }
        return client.draft != nil || client.armed != nil ? .bolus : .tab(.now)
    }

    func title(_ tab: Tab) -> String {
        let alerts = client.alerts.items.count
        return tab == .alerts && alerts > 0 ? "Alerts (\(alerts))" : tab.rawValue
    }

    /// What the link's words say, as a dot: faBolus answered just now and has the pump.
    var isLinked: Bool {
        isPaired && client.contact.isLive(now: client.now) && client.status?.payload.pumpLink == .connected
    }

    /// The request whose ending was in front of the user, on the Now tab.
    private var seenRequest: String?

    /// Where a click on the menu bar item leads: to what it marks, and otherwise back to the last tab. The slim panel
    /// has an alert on a screen of its own, which it opens on until the user has closed it.
    func turnToWhatMatters() {
        let marked = menuBar.bolus != nil
        if settings.isSlim {
            let top = BolusWords.topAlert(client.alerts.items)
            let isNew = top.map { $0.severity != .info && !closedAlerts.contains($0.id) } ?? false
            tab = isNew && !marked ? .alerts : .now
        } else if marked || !client.alerts.items.isEmpty {
            tab = .now
        }
    }

    /// The slim panel's alerts the user has closed, and the request whose result they have.
    @ObservationIgnored private var closedAlerts: Set<String> = []
    private var closedResult: ClosedResult?

    /// Closing one still going hides it until it ends; how it ended is then shown.
    private struct ClosedResult: Equatable {
        let id: String
        let wasGoing: Bool
    }

    func closeAlerts() {
        closedAlerts = Set(client.alerts.items.map(\.id))
        tab = .now
    }

    func closeResult() {
        closedResult = client.sent.map { ClosedResult(id: $0.id, wasGoing: $0.isGoing) }
        client.forgetSettled()
    }

    /// What the slim panel has on it: as the iPhone's Live Activity, one screen at a time, all of one size.
    enum SlimScreen {
        case review(OutcomeReview), bolus, asked(SentBolus), result(SentBolus), home, alerts, chart, details
    }

    var slimScreen: SlimScreen {
        switch shown {
        case .review(let review): return .review(review)
        case .bolus: return .bolus
        case .tab(.alerts): return .alerts
        case .tab(.chart): return .chart
        case .tab(.details): return .details
        case .tab(.now): break
        }
        guard let sent = client.sent, closedResult != ClosedResult(id: sent.id, wasGoing: sent.isGoing) else {
            return .home
        }
        if sent.isConfirmable(client.now) { return .asked(sent) }
        let active = client.status?.payload.activeBolus
        // An extended one goes on for hours: the first screen says so, beside the glucose.
        if sent.isGoing { return sent.payload.extended != nil && active != nil ? .home : .result(sent) }
        // One going from anywhere, with its Cancel, comes before how this one ended.
        return active == nil && (sent.needsUser || sent.changedRecently(client.now)) ? .result(sent) : .home
    }

    func panelChanged(open: Bool) {
        if tab == .now, let sent = client.sent, !sent.isGoing { seenRequest = sent.id }
        client.panel(open: open)
        tick()
    }

    var menuBar: MenuBarContent {
        MenuBarContent(
            settings.menuBar, snapshot: client.facts.snapshot(readings: client.readings),
            alerts: client.alerts.items.map(\.severity), phoneConnected: client.contact.connected,
            bolus: BolusWords.menuBar(client, seen: seenRequest), now: client.now.date)
    }

    var linkText: String {
        BolusWords.link(client, paired: isPaired, bluetoothProblem: link.bluetoothProblem)
    }

    // MARK: The settings window

    func showSettings(_ page: SettingsPage = .menuBar) {
        let shown = settingsWindow ?? SettingsWindow(model: self)
        settingsWindow = shown
        shown.show(page)
    }
}

/// The open bolus request, in the app's own defaults: small, and there after a crash.
@MainActor
final class RequestStore: ClientStore {
    private static let key = "openBolusRequest"
    func loadRequest() -> Data? { UserDefaults.standard.data(forKey: Self.key) }
    func saveRequest(_ data: Data?) {
        if let data {
            UserDefaults.standard.set(data, forKey: Self.key)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
    }
}
