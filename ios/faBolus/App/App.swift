import Alerts
import MacCentral
import PhoneApp
import SwiftUI
import UserNotifications
import WatchLink
import StatusContent
import WidgetKit
import faBolusCore
import os

@main
struct FaBolusApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // Nothing until the phone's first unlock since it started (`FirstUnlock`): no screen shows before it
            // anyway, and a model built then would read the app's data as missing.
            Group {
                if let model = delegate.model {
                    RootView(model: model)
                        .environment(\.watchSetup, delegate.watch)
                        .environment(\.macCentral, delegate.macs)
                        .environment(\.appleWatchSetup, delegate.appleWatch)
                        .onChange(of: scenePhase, initial: true) { _, phase in
                            Task {
                                await model.sceneChanged(active: phase == .active)
                                if phase == .active {
                                    await model.resumeBackupSourceAfterHold()
                                    await model.rereadFocusFilter()
                                }
                            }
                        }
                } else {
                    Text("faBolus starts once your iPhone has been unlocked.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
            .onOpenURL { url in delegate.open(url) }
        }
    }
}

/// Builds the app's state when the process starts, so a background relaunch (CoreBluetooth restoring the
/// pump or a CGM, with no view at all) runs the same session, notifications and watch link as a launch
/// the user opens. Not before the phone's first unlock since it started: until then the app's settings,
/// files and Keychain items can't be read, and a model built on them would take the paired pump for none and
/// the launch for a first one, whose wipe removes the pairing. It is built at that unlock instead.
@MainActor
@Observable
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Made by the model, when it builds the watch link.
    private(set) var watch: WatchSetup?
    /// The link to the paired Mac, made with the watch's.
    private(set) var macs: MacCentral?
    /// The link to the Apple Watch, made with the watch's; `nil` in a build without its app.
    private(set) var appleWatch: AppleWatchSetup?
    let liveActivity = LiveActivityHost()
    /// The app's state, once the phone has been unlocked since it started.
    private(set) var model: AppModel?
    @ObservationIgnored private var unlockWait: (any NSObjectProtocol)?
    @ObservationIgnored private var unlockPoll: Timer?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(AlertNotificationCategories.registered())
        // An app the user brings to the foreground proves the first unlock: it builds then whatever the checks
        // say, so a launch held before the unlock and suspended since still starts when opened.
        becameActive = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model == nil else { return }
                Self.firstUnlock.repair()
                self.build(application)
            }
        }
        if Self.isMock || isReady() {
            build(application)
        } else {
            waitForFirstUnlock(application)
        }
        return true
    }

    private static let directory = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: StatusSnapshotStore.appGroupID)
    private static let firstUnlock = FirstUnlock(directory: directory)
    private static let log = Logger(subsystem: "com.fabolus.app", category: "app")
    nonisolated private static let waitingNotice = "fabolus.waitingForFirstUnlock"
    @ObservationIgnored private var becameActive: (any NSObjectProtocol)?
    @ObservationIgnored private var pendingURL: URL?

    /// The app's data can be read: the first unlock has happened, and the settings don't read as unset beside
    /// this app's install mark (which would build on defaults, the remote limits among them).
    private func isReady() -> Bool {
        guard Self.firstUnlock.hasHappened() else { return false }
        let wipe = FirstLaunchWipe(appGroupID: StatusSnapshotStore.appGroupID, appGroupDirectory: Self.directory)
        return !wipe.settingsLookUnread
    }

    private static var isMock: Bool {
        #if DEBUG
        return DebugMock.isOn
        #else
        return false
        #endif
    }

    /// The first unlock: iOS says protected data became available. A timer checks too, in case that comes
    /// before the files can be read.
    private func waitForFirstUnlock(_ application: UIApplication) {
        Self.log.notice("launch: waiting for the first unlock before building")
        // iOS may suspend this launch before the unlock, and nothing then wakes it: the lock screen says to
        // open faBolus, until the app is built.
        let content = UNMutableNotificationContent()
        content.title = "faBolus isn't running yet"
        content.body = "Open faBolus after unlocking your iPhone to start pump and CGM alerts."
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: Self.waitingNotice, content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)))
        let check: @MainActor () -> Void = { [weak self] in
            guard let self, self.model == nil, self.isReady() else { return }
            self.build(application)
        }
        unlockWait = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { check() } }
        unlockPoll = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated { check() }
        }
    }

    private func build(_ application: UIApplication) {
        guard model == nil else { return }
        if let unlockWait { NotificationCenter.default.removeObserver(unlockWait) }
        unlockWait = nil
        unlockPoll?.invalidate()
        unlockPoll = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.waitingNotice])
        center.removeDeliveredNotifications(withIdentifiers: [Self.waitingNotice])
        let model = AppModel(environment: environment())
        self.model = model
        appleWatch?.follow(model)
        if let url = pendingURL {
            pendingURL = nil
            open(url)
        }
        // Before the launch, so a Live Activity tap that launched the app waits for no one. The model
        // judges each tap from its own state, whatever that is when it arrives.
        LiveActivityActions.handler = { tap, unlocked in await model.liveActivityTapped(tap, unlocked: unlocked) }
        StatusControlActions.handler = { control, on in try await model.setControl(control, on: on) }
        model.readFocusFilter = { await NightFocusFilter.resync() }
        IntentHost.model = model
        // Stop on one of faBolus's alarms acknowledges its alert, as a tap on its notification does.
        AlarmStopIntents.make = { AlarmStopIntent(alertIdentifier: $0) }
        AlarmAcknowledgements.shared.setHandler { await model.acknowledgeAlert($0) }
        // `.inactive` during a launch the user opened, `.background` for a relaunch with no view (Bluetooth
        // restoration). The scene's own phase follows and wins.
        let active = application.applicationState != .background
        Task {
            await model.launch(appActive: active)
            // A Focus change iOS sent while the build waited was not saved (`NightFocusFilter.save`): the filter
            // it has applied now is read again, so quiet mode doesn't follow the Focus from before a restart, and a
            // Control-IQ start saved by an earlier process waits for it.
            await model.rereadFocusFilter()
            // After the alert pipeline has started, so a first-launch prompt can't race its clean-up. A new install is
            // told what the notifications are first, and asked as that note closes.
            // So is someone whose newly paired pump has no screen, whose note says more.
            if model.settings.notificationDisclosureShown, !model.owesScreenlessNote { await Self.askToNotify() }
        }
    }

    static func askToNotify() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: notificationOptions)
    }

    /// What the app asks to notify with. Critical Alerts only in a build with Apple's entitlement, which marks
    /// itself with `FaBolusCriticalAlerts` in its Info.plist (website/docs/build/advanced.md says how): asking without
    /// it gets nothing, and the alarm falls back to an iOS alarm or the app's own sound either way.
    static var notificationOptions: UNAuthorizationOptions {
        let entitled = Bundle.main.object(forInfoDictionaryKey: "FaBolusCriticalAlerts") as? Bool == true
        return entitled ? [.alert, .sound, .badge, .criticalAlert] : [.alert, .sound, .badge]
    }

    private func environment() -> AppEnvironment {
        let reload = { WidgetCenter.shared.reloadAllTimelines() }
        let makeWatch: () -> (any WatchTransport)? = { [weak self] in
            guard let self else { return nil }
            watch = WatchSetup.make()
            return watch?.transport
        }
        let makeMacs: () -> [any WatchTransport] = { [weak self] in
            guard let self else { return [] }
            let central = MacCentral()
            // Bolusing is allowed to one Mac, never handed on to the next in its place.
            central.onPeerChanged = { [weak self] slot in self?.model?.settings.macsMayBolus.remove(slot) }
            macs = central
            return central.links
        }
        let makeAppleWatch: () -> (any WatchTransport)? = { [weak self] in
            guard let self else { return nil }
            appleWatch = AppleWatchSetup.make()
            return appleWatch?.transport
        }
        let reloadControls = { ControlCenter.shared.reloadAllControls() }
        // A hash of each pairing, for a backup to tell the same Mac by.
        let pairedMacs: @MainActor () -> [Int: String] = { [weak self] in
            Dictionary(
                uniqueKeysWithValues: (self?.macs?.links ?? []).enumerated().compactMap { slot, link in
                    link.peer.map { (slot, $0.fingerprint) }
                })
        }
        #if DEBUG
        if DebugMock.isOn {
            let mock = DebugMock.pump
            mock.runInRealTime()
            DebugMock.runLaunchScenario()
            mock.applyFakeAnswers(DebugOverrides(defaults: .standard))
            var env = mock.environment(
                directory: DebugMock.directory, settings: .standard, paired: true,
                notifications: AppEnvironment.deviceNotifications(), statusStore: StatusSnapshotStore(),
                reloadWidgets: reload,
                liveActivity: liveActivity, runsTimers: true)
            env.makeWatchTransport = makeWatch
            env.makeMacTransports = makeMacs
            env.makeAppleWatchTransport = makeAppleWatch
            env.reloadControls = reloadControls
            env.pairedMacs = pairedMacs
            env.appRevision = AppRevision.commit
            return env
        }
        #endif
        var env = AppEnvironment.device(
            makeWatchTransport: makeWatch, reloadWidgets: reload, liveActivity: liveActivity)
        env.makeMacTransports = makeMacs
        env.makeAppleWatchTransport = makeAppleWatch
        env.reloadControls = reloadControls
        env.pairedMacs = pairedMacs
        env.appRevision = AppRevision.commit
        return env
    }

    func applicationWillTerminate(_ application: UIApplication) { model?.willTerminate() }

    func open(_ url: URL) {
        // One that opens the app before the build waits for it, then goes as it would have.
        guard model != nil else {
            pendingURL = url
            return
        }
        if url.scheme == DeepLink.scheme {
            if url.host == "bolus" { model?.openBolusRequested = true }
        } else {
            watch?.handleOpenURL(url)
        }
    }

    /// The model, built first if the app's data can be read: a notification's answer that arrives while the
    /// model waits for the first unlock is kept, not dropped, once it can be.
    private func readyModel() -> AppModel? {
        if model == nil, isReady() { build(UIApplication.shared) }
        return model
    }

    // MARK: Notifications

    // Both take iOS's completion handler rather than being `async`: an `async` one calls it on whatever thread its
    // work ended on, and iOS, which updates the app's snapshot in it, ends the app when that isn't the main one.

    /// Apple calls this only in the foreground; the alert shows there too.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // The waiting notice is for a held app: one in the foreground has been built, or is about to be.
        completionHandler(notification.request.identifier == Self.waitingNotice ? [] : [.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let answer = NotificationAnswer(
            action: response.actionIdentifier, category: response.notification.request.content.categoryIdentifier,
            userInfo: response.notification.request.content.userInfo)
        // Called once, on the main actor, and used nowhere else.
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            // Awaited, so iOS keeps a background launch running while a clear waits for the pump and is sent.
            await self.take(answer)
            done()
        }
    }

    /// Any response to an alert that repeats until acknowledged (a tap, a swipe-away, an action) acknowledges it.
    /// "Clear" on a pump alert's notification clears it on the pump. The missed-meal notice's "Bolus" (or a tap)
    /// opens the bolus screen and "Dismiss" (or a swipe) sets it aside; either withdraws it from the watch too.
    private func take(_ answer: NotificationAnswer) async {
        if let acknowledged = answer.acknowledged, let model = readyModel() {
            await model.acknowledgeAlert(acknowledged)
        }
        if let missedMeal = answer.missedMeal {
            guard let model = readyModel() else { return }
            await model.missedMealAddressed(openBolus: missedMeal == .bolus)
            return
        }
        guard let alert = answer.clears, let model = readyModel() else { return }
        _ = await model.clearFromNotification(alert)
    }
}

/// What a response to one of faBolus's notifications asks for.
private struct NotificationAnswer: Sendable {
    let acknowledged: String?
    let missedMeal: AlertNotificationCategories.MissedMealResponse?
    let clears: PumpAlert?

    init(action: String, category: String, userInfo: [AnyHashable: Any]) {
        acknowledged = AlertNotificationCategories.alertToAcknowledge(userInfo: userInfo)
        missedMeal = AlertNotificationCategories.missedMealResponse(
            actionIdentifier: action, categoryIdentifier: category)
        clears = AlertNotificationCategories.pumpAlertToClear(actionIdentifier: action, userInfo: userInfo)
    }
}
