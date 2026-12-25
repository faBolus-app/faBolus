import Connectivity
import Foundation
import PhoneConnection
import RemoteClient
import StatusContent
import SwiftUI
import UserNotifications
import WatchConnectivity
import WatchContent
import WatchKit
import WidgetKit

/// The app's parts, joined: the connection to the iPhone, the client that speaks over it, the flow of the screens, the
/// clock that ages what they show, and what is saved for the watch face. Built at launch, with or without a screen, since
/// watchOS also starts the app in the background to take a status for the face.
@MainActor
final class WatchApp: NSObject, WKApplicationDelegate {
    private static let introKey = "bolusIntroSeen"

    let flow: WatchFlow
    private let face = StatusSnapshotStore()
    private var lastFace: (snapshot: StatusSnapshot, at: Date)?
    private var ticker: Task<Void, Never>?
    private var connectivityTasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    /// A notification opened before the phone has listed its alert.
    private var opened: (names: [String], bolus: Bool, at: Date)?

    override init() {
        let client = RemoteClient(
            transport: PhoneConnection(session: SystemConnectivity()), store: RequestStore(),
            appVersion: Bundle.main.appVersion)
        flow = WatchFlow(
            client: client, introSeen: { UserDefaults.standard.bool(forKey: Self.introKey) },
            sawIntro: { UserDefaults.standard.set(true, forKey: Self.introKey) })
        super.init()
        client.onStatus = { [weak self] in self?.statusChanged() }
        flow.onBuzz = { Self.buzz($0) }
    }

    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
        flow.client.start()
    }

    /// The app is in front and the wrist up, or not. The clock runs only then: watchOS draws the dimmed screen by itself.
    func looking(_ on: Bool) {
        ticker?.cancel()
        ticker = nil
        flow.looking(on)
        guard on else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    private func tick() {
        flow.tick()
        guard let opened else { return }
        // The phone's first status lists it, or it has gone.
        if flow.openNotification(opened.names, bolus: opened.bolus) || Date().timeIntervalSince(opened.at) > 15 {
            self.opened = nil
        }
    }

    // MARK: The watch face

    private func statusChanged() {
        let now = Date()
        if let snapshot = flow.client.facts.snapshot() {
            face.save(snapshot)
            if FaceTimeline.isDue(snapshot, after: lastFace, now: now) {
                lastFace = (snapshot, now)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        finishConnectivityTasks()
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            guard let connectivity = task as? WKWatchConnectivityRefreshBackgroundTask else {
                task.setTaskCompletedWithSnapshot(false)
                continue
            }
            connectivityTasks.append(connectivity)
        }
        // The status may have come before the task did, or never come: watchOS ends an app that keeps one.
        Task {
            try? await Task.sleep(for: .seconds(5))
            finishConnectivityTasks(always: true)
        }
    }

    private func finishConnectivityTasks(always: Bool = false) {
        guard always || !WCSession.default.hasContentPending else { return }
        for task in connectivityTasks { task.setTaskCompletedWithSnapshot(false) }
        connectivityTasks = []
    }

    // MARK: Haptics

    private static func buzz(_ buzz: WatchFlow.Buzz) {
        let device = WKInterfaceDevice.current()
        guard buzz == .critical else { return device.play(.notification) }
        Task {
            for _ in 0..<3 {
                device.play(.notification)
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }
}

/// Notifications iOS sends on from the iPhone. The watch app posts none of its own, so nothing is announced twice.
extension WatchApp: UNUserNotificationCenterDelegate {
    /// Every name the phone gives a notification's alert: the request's own, and the alert a repeat is of.
    nonisolated private static func names(_ request: UNNotificationRequest) -> [String] {
        [request.identifier, request.content.userInfo["acknowledges"] as? String].compactMap { $0 }
    }

    /// With the app in front, its own card announces the alerts it lists; any other comes as it would.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        return await flow.announces(identifier) ? [] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let names = Self.names(response.notification.request)
        let action = response.actionIdentifier
        await open(names, action: action)
    }

    /// Only what opens the app is this app's: iOS gives the iPhone the actions that don't.
    private func open(_ names: [String], action: String) {
        let bolus = action == "MISSED_MEAL_BOLUS"
        guard bolus || action == UNNotificationDefaultActionIdentifier else { return }
        if !flow.openNotification(names, bolus: bolus) { opened = (names, bolus, Date()) }
    }
}

/// The open bolus request, in the app's own defaults: small, and there after watchOS has ended the app.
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
