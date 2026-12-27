import Alerts
import Foundation
import GlucoseSources
import HueLights
import NightscoutUpload
import PumpSession
import TandemBLE
import WatchLink
import StatusContent
import faBolusCore

#if canImport(UIKit)
import UIKit
#endif

/// Everything the app's state is built from. The app passes the real parts (`AppEnvironment.device`); tests
/// and the debug-only mock pass a scripted pump, files in a temporary folder and fakes.
@MainActor
public struct AppEnvironment {
    public var appGroupID: String?
    /// Where the ledger, the session's record and the alert files live: the App Group container.
    public var dataDirectory: URL?
    public var settingsDefaults: UserDefaults
    /// The history store's file; `nil` is SwiftData's default location.
    public var historyStoreURL: URL?
    public var historyInMemory = false
    /// The first-launch wipe, run before anything else is built; `nil` skips it.
    public var wipe: FirstLaunchWipe?
    /// The one pump link, created once at launch with the pump's restore identifier, for the models the session
    /// connects to (`sessionConfiguration.support`), so the link and the session's gates take them from one value.
    public var makeConnection: (PumpSupport) -> PumpConnection
    public var pairingSecrets: PairingSecrets
    public var notifications: any NotificationScheduling
    public var glucoseSources: GlucoseSourceRegistry
    /// Where the Hue bridge's application key is kept.
    public var hueSecrets: any SecretStore = KeychainSecretStore(service: HueStore.keychainService)
    /// Where the Nightscout site's access token is kept.
    public var nightscoutSecrets: any SecretStore = KeychainSecretStore(service: NightscoutStore.keychainService)
    /// Makes the requests to a Nightscout site.
    public var makeNightscoutAPI: @Sendable (NightscoutSite, NightscoutToken) -> any NightscoutAPI = {
        NightscoutClient(site: $0, token: $1)
    }
    /// The event log takes what `AppErrors` is told. One app a process: the errors come from every package.
    public var takesAppErrors = false
    /// Background time to finish an upload in; `nil` where there is none to ask for.
    public var nightscoutBackgroundTime: (any LinkBackgroundTime)?
    /// This phone's battery now; `nil` where it can't be read.
    public var phoneBattery: @MainActor () -> PhoneBattery? = { nil }
    /// Makes the watch's transport, `nil` when this build has none. Called once, after the first-launch wipe,
    /// because the transport reads the user's settings.
    public var makeWatchTransport: () -> (any WatchTransport)?
    /// Makes a transport for each place the iPhone has for a Mac, paired or empty, as `makeWatchTransport` does the
    /// watch's.
    public var makeMacTransports: () -> [any WatchTransport] = { [] }
    /// Makes the Apple Watch's transport, `nil` when this build has no app for one, as `makeWatchTransport` does the
    /// Garmin's.
    public var makeAppleWatchTransport: () -> (any WatchTransport)? = { nil }
    /// The Macs paired, a fingerprint of each pairing by its place.
    public var pairedMacs: @MainActor () -> [Int: String] = { [:] }
    /// The app's own folder in iCloud Drive; `nil` in a build without iCloud (a free Apple account), and with no iCloud
    /// account on the phone. It can take seconds, off the main actor.
    public var iCloudFolder: @Sendable () async -> URL? = { nil }
    /// Where the automatic backups' key is kept.
    public var backupSecrets: any SecretStore = KeychainSecretStore(service: AutomaticBackup.keychainService)
    public var watchClock: (any WatchLinkClock)?
    /// How the Garmin watch's link is paced; an Apple Watch's and a Mac's keep the plain one.
    public var watchLinkConfiguration = WatchLinkConfiguration.garmin
    /// Background time to finish sending the watch a new alert; `nil` where there is none to ask for.
    public var watchBackgroundTime: (any LinkBackgroundTime)?
    public var statusStore: StatusSnapshotStore
    /// Asks WidgetKit to re-read the snapshot.
    public var reloadWidgets: () -> Void
    /// Asks WidgetKit to draw the controls again.
    public var reloadControls: () -> Void = {}
    public var liveActivity: (any LiveActivityHosting)?
    public var sessionConfiguration = PumpSession.Configuration()
    /// The session and alerts run their own timers; tests drive them instead.
    public var runsTimers = true
    public var clock: @Sendable () -> Date = { Date() }
    /// The pump session's monotonic clock, which times its intervals; the scripted pump's in the mock and
    /// tests, so it moves with `clock`.
    public var uptime: @Sendable () -> Double = SessionClock.system.uptime
    /// Waits this many seconds on the app's clock: real time in the app, the scripted clock in the mock and
    /// tests, so a retry's wait moves with the pump it waits for.
    public var wait: @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    /// The commit this build was made from, for the diagnostics.
    public var appRevision = ""
    /// Turned on by the debug-only mock pump.
    public var isMock = false

    public init(
        appGroupID: String?, dataDirectory: URL?, settingsDefaults: UserDefaults, historyStoreURL: URL? = nil,
        wipe: FirstLaunchWipe?, makeConnection: @escaping (PumpSupport) -> PumpConnection,
        pairingSecrets: PairingSecrets,
        notifications: any NotificationScheduling, glucoseSources: GlucoseSourceRegistry,
        watchTransport: (any WatchTransport)?, watchClock: (any WatchLinkClock)? = nil,
        statusStore: StatusSnapshotStore,
        reloadWidgets: @escaping () -> Void, liveActivity: (any LiveActivityHosting)?
    ) {
        self.appGroupID = appGroupID
        self.dataDirectory = dataDirectory
        self.settingsDefaults = settingsDefaults
        self.historyStoreURL = historyStoreURL
        self.wipe = wipe
        self.makeConnection = makeConnection
        self.pairingSecrets = pairingSecrets
        self.notifications = notifications
        self.glucoseSources = glucoseSources
        self.makeWatchTransport = { watchTransport }
        self.watchClock = watchClock
        self.statusStore = statusStore
        self.reloadWidgets = reloadWidgets
        self.liveActivity = liveActivity
    }

    /// The app on a phone: the real pump link, notifications, CGM sources and stores.
    public static func device(
        makeWatchTransport: @escaping () -> (any WatchTransport)?, reloadWidgets: @escaping () -> Void,
        liveActivity: (any LiveActivityHosting)?
    ) -> AppEnvironment {
        let group = StatusSnapshotStore.appGroupID
        let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        #if canImport(UIKit)
        let backgroundTime: (any LinkBackgroundTime)? = PumpBackgroundTime()
        let watchBackgroundTime: (any LinkBackgroundTime)? = PumpBackgroundTime(name: "watch alert")
        let nightscoutBackgroundTime: (any LinkBackgroundTime)? = PumpBackgroundTime(name: "Nightscout upload")
        #else
        let backgroundTime: (any LinkBackgroundTime)? = nil
        let watchBackgroundTime: (any LinkBackgroundTime)? = nil
        let nightscoutBackgroundTime: (any LinkBackgroundTime)? = nil
        #endif
        return AppEnvironment(
            appGroupID: group, dataDirectory: directory, settingsDefaults: .standard,
            wipe: FirstLaunchWipe(appGroupID: group, appGroupDirectory: directory),
            makeConnection: { support in
                PumpConnection(
                    restoreIdentifier: AppModel.pumpRestoreIdentifier,
                    config: PumpSession.linkConfiguration(for: support), backgroundTime: backgroundTime)
            },
            pairingSecrets: PairingSecrets(), notifications: Self.deviceNotifications(),
            glucoseSources: GlucoseSourceRegistry(), watchTransport: nil, statusStore: StatusSnapshotStore(),
            reloadWidgets: reloadWidgets, liveActivity: liveActivity
        ).with {
            $0.takesAppErrors = true
            $0.makeWatchTransport = makeWatchTransport
            $0.iCloudFolder = {
                FileManager.default.url(forUbiquityContainerIdentifier: nil)?.appendingPathComponent("Documents")
            }
            $0.watchBackgroundTime = watchBackgroundTime
            $0.nightscoutBackgroundTime = nightscoutBackgroundTime
            #if canImport(UIKit)
            $0.phoneBattery = {
                UIDevice.current.isBatteryMonitoringEnabled = true
                return PhoneBattery(
                    level: UIDevice.current.batteryLevel,
                    isCharging: [.charging, .full].contains(UIDevice.current.batteryState))
            }
            #endif
        }
    }

    /// The notification center with the alarms that sound past it on a phone (an iOS alarm, the app's own
    /// sound). A Critical Alert needs nothing more: it is the notification itself.
    public static func deviceNotifications() -> any NotificationScheduling {
        #if os(iOS)
        return AlarmingScheduler(notifications: UserNotificationScheduler(), alarms: PhoneAlarms())
        #else
        return UserNotificationScheduler()
        #endif
    }

    private func with(_ change: (inout AppEnvironment) -> Void) -> AppEnvironment {
        var copy = self
        change(&copy)
        return copy
    }
}

/// Starts, updates and ends the Live Activity. The app's implementation uses ActivityKit.
@MainActor
public protocol LiveActivityHosting: AnyObject {
    /// Whether one is showing and still updated by iOS (active or stale).
    var isRunning: Bool { get }
    /// Whether iOS lists any, an ended one still on the Lock Screen included.
    var anyListed: Bool { get }
    /// Whether the one showing is due to be replaced or ended for its age (`LiveActivityPlan`), so `show` is worth
    /// calling though nothing in it changed.
    func isDue(_ content: LiveActivityContent, appActive: Bool) -> Bool
    /// Shows `content`, starting the Live Activity if there is none. Starting only works with the app in
    /// the foreground; an update works in the background too.
    func show(_ content: LiveActivityContent, staleDate: Date?, appActive: Bool)
    func end()
    /// Waits for the last update sent to reach ActivityKit.
    func flush() async
}

extension LiveActivityHosting {
    public var anyListed: Bool { isRunning }
    public func isDue(_ content: LiveActivityContent, appActive: Bool) -> Bool { false }
    public func flush() async {}
}
