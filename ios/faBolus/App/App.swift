import Alerts
import PhoneApp
import SwiftUI
import UserNotifications
import WatchLink
import StatusContent
import WidgetKit
import faBolusCore

@main
struct FaBolusApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // Nothing until the phone's first unlock since it started (`FirstUnlock`): no screen shows before it
            // anyway, and a model built then would read the app's data as missing.
            if let model = delegate.model {
                RootView(model: model)
                    .environment(\.watchSetup, delegate.watch)
                    .onOpenURL { url in delegate.open(url) }
                    .onChange(of: scenePhase, initial: true) { _, phase in
                        Task {
                            await model.sceneChanged(active: phase == .active)
                            if phase == .active {
                                await model.resumeBackupSourceAfterHold()
                                await NightFocusFilter.resync()
                            }
                        }
                    }
            } else {
                Color(.systemBackground).ignoresSafeArea()
            }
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
        if Self.isMock || Self.firstUnlock.hasHappened() {
            build(application)
        } else {
            waitForFirstUnlock(application)
        }
        return true
    }

    private static let firstUnlock = FirstUnlock(
        directory: FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: StatusSnapshotStore.appGroupID))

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
        let check: @MainActor () -> Void = { [weak self] in
            guard let self, self.model == nil, Self.firstUnlock.hasHappened() else { return }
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
        let model = AppModel(environment: environment())
        self.model = model
        // Before the launch, so a Live Activity tap that launched the app waits for no one. The model
        // judges each tap from its own state, whatever that is when it arrives.
        LiveActivityActions.handler = { tap, unlocked in await model.liveActivityTapped(tap, unlocked: unlocked) }
        IntentHost.model = model
        // Stop on one of faBolus's alarms acknowledges its alert, as a tap on its notification does.
        AlarmStopIntents.make = { AlarmStopIntent(alertIdentifier: $0) }
        AlarmAcknowledgements.shared.setHandler { await model.acknowledgeAlert($0) }
        // `.inactive` during a launch the user opened, `.background` for a relaunch with no view (Bluetooth
        // restoration). The scene's own phase follows and wins.
        let active = application.applicationState != .background
        Task {
            await model.launch(appActive: active)
            // After the alert pipeline has started, so a first-launch prompt can't race its clean-up.
            _ = try? await center.requestAuthorization(options: Self.notificationOptions)
        }
    }

    /// What the app asks to notify with. Critical Alerts only in a build with Apple's entitlement, which marks
    /// itself with `FaBolusCriticalAlerts` in its Info.plist (docs/build/advanced.md says how): asking without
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
        #if DEBUG
        if DebugMock.isOn {
            let mock = DebugMock.pump
            mock.runInRealTime()
            var env = mock.environment(
                directory: DebugMock.directory, settings: .standard, paired: true,
                notifications: AppEnvironment.deviceNotifications(), statusStore: StatusSnapshotStore(),
                reloadWidgets: reload,
                liveActivity: liveActivity, runsTimers: true)
            env.makeWatchTransport = makeWatch
            return env
        }
        #endif
        return .device(makeWatchTransport: makeWatch, reloadWidgets: reload, liveActivity: liveActivity)
    }

    func applicationWillTerminate(_ application: UIApplication) { model?.willTerminate() }

    func open(_ url: URL) {
        if url.scheme == DeepLink.scheme {
            if url.host == "bolus" { model?.openBolusRequested = true }
        } else {
            watch?.handleOpenURL(url)
        }
    }

    // MARK: Notifications

    /// Apple calls this only in the foreground; the alert shows there too.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Any response to an alert that repeats until acknowledged (a tap, a swipe-away, an action) acknowledges it.
    /// "Clear" on a pump alert's notification clears it on the pump. The missed-meal notice's "Bolus" (or a tap)
    /// opens the bolus screen and "Dismiss" (or a swipe) sets it aside; either withdraws it from the watch too.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    )
        async
    {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let category = response.notification.request.content.categoryIdentifier
        if let acknowledged = AlertNotificationCategories.alertToAcknowledge(userInfo: info),
            let model = await MainActor.run(body: { [weak self] in self?.model })
        {
            await model.acknowledgeAlert(acknowledged)
        }
        if let answer = AlertNotificationCategories.missedMealResponse(
            actionIdentifier: action, categoryIdentifier: category)
        {
            guard let model = await MainActor.run(body: { [weak self] in self?.model }) else { return }
            await model.missedMealAddressed(openBolus: answer == .bolus)
            return
        }
        guard let alert = AlertNotificationCategories.pumpAlertToClear(actionIdentifier: action, userInfo: info) else {
            return
        }
        // Awaited, so iOS keeps a background launch running while the clear waits for the pump and is sent.
        guard let model = await MainActor.run(body: { [weak self] in self?.model }) else { return }
        _ = await model.clearFromNotification(alert)
    }
}
