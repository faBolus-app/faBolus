import Connectivity
import Foundation
import OwnGlucose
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
    /// Glucose with no iPhone to ask, from the sensor and Dexcom Share, as far as the iPhone lets the watch.
    private let own = OwnGlucose()
    /// What the watch face was last drawn from while that was the watch's own, and when.
    private var drawnOwn: (snapshot: StatusSnapshot, at: Date)?
    /// Bluetooth's calls to run, each finished once: watchOS may hand one over again, and finishing it twice ends the app.
    /// Kept themselves, not their addresses, which a later one can have again.
    private var bluetoothTasks: [WKBluetoothAlertRefreshBackgroundTask] = []
    private var lookedAt: Date?
    /// The iPhone is given this long to answer before the watch looks for itself.
    private static let phoneSeconds: TimeInterval = 4
    /// watchOS decides when the app really runs, and at most a few times an hour.
    private static let backgroundSeconds: TimeInterval = 15 * 60
    private var ticker: Task<Void, Never>?
    private var connectivityTasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    /// A notification opened before the phone has listed its alert.
    private var opened: (names: [String], bolus: Bool, at: Date)?

    override init() {
        let connection = PhoneConnection(session: SystemConnectivity())
        let client = RemoteClient(
            transport: connection, store: RequestStore(),
            appVersion: Bundle.main.appVersion)
        flow = WatchFlow(
            client: client, wearer: PasscodeCheck(), introSeen: { UserDefaults.standard.bool(forKey: Self.introKey) },
            sawIntro: { UserDefaults.standard.set(true, forKey: Self.introKey) })
        super.init()
        client.onStatus = { [weak self] in self?.statusChanged() }
        flow.onBuzz = { Self.buzz($0) }
        connection.onDexcomAccess = { [weak self] in self?.own.take($0) }
        connection.onSensorEnded = { [weak self] in self?.own.stopSensor(revision: $0) }
        own.onChange = { [weak self] in self?.showOwn() }
        showOwn()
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
        if on { own.lookAgain() }
        lookedAt = on ? Date() : nil
        guard on else { return readLaterInBackground() }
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
        // Their ages go on.
        if flow.screen == .details { flow.ownLines = own.lines }
        openAskedBolus()
        if !flow.phoneAnswers, let lookedAt, Date().timeIntervalSince(lookedAt) >= Self.phoneSeconds {
            Task { await own.readIfDue(known: phoneReadingAt) }
        }
        guard let opened else { return }
        // The phone's first status lists it, or it has gone.
        if flow.openNotification(opened.names, bolus: opened.bolus) || Date().timeIntervalSince(opened.at) > 15 {
            self.opened = nil
        }
    }

    /// The Bolus control opened the app. Not one from too long ago: the entry then comes up under a finger that has moved on.
    private func openAskedBolus() {
        guard let asked = OpenBolus.askedAt else { return }
        let isLate = abs(Date().timeIntervalSince(asked)) > 15
        if isLate || flow.openEntryWhenReady() { OpenBolus.askedAt = nil }
    }

    // MARK: Glucose without the iPhone

    private func showOwn() {
        flow.ownReading = own.reading
        flow.ownReadingProblem = own.isRefused ? "Dexcom refused the sign-in" : nil
        flow.ownLines = own.lines
        drawOwn()
    }

    /// The watch face again, when the reading it would show is the watch's own and has changed enough: the sensor brings one
    /// every 5 minutes, more than watchOS draws in a day.
    private func drawOwn() {
        let now = Date()
        let shown = OwnReading.fill(face.load(), with: own.reading, at: now)
        guard shown?.glucoseSourceName != nil || drawnOwn != nil else { return }
        guard OwnReading.isDue(shown, after: drawnOwn, now: now) else { return }
        drawnOwn = shown.map { ($0, now) }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Of the readings the phone sent, the last one saved.
    private var phoneReadingAt: Date? {
        (flow.client.facts.snapshot() ?? face.load())?.glucose?.agedFrom
    }

    /// For the watch face, with the app closed.
    private func readLaterInBackground() {
        guard own.readsShare else { return }
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: Date().addingTimeInterval(Self.backgroundSeconds), userInfo: nil
        ) { _ in }
    }

    private func readInBackground(_ task: WKApplicationRefreshBackgroundTask) {
        readLaterInBackground()
        // Given back once, when the reading came or before watchOS would end the app for keeping it.
        var held: WKApplicationRefreshBackgroundTask? = task
        let finish = {
            held?.setTaskCompletedWithSnapshot(false)
            held = nil
        }
        Task {
            await own.readIfDue(known: phoneReadingAt)
            finish()
        }
        Task {
            try? await Task.sleep(for: .seconds(12))
            finish()
        }
    }

    /// The sensor connected with the app closed: it is kept running while the reading comes.
    private func stayForBluetooth(_ task: WKBluetoothAlertRefreshBackgroundTask) {
        guard !bluetoothTasks.contains(where: { $0 === task }) else { return }
        bluetoothTasks = bluetoothTasks.suffix(63) + [task]
        Task {
            try? await Task.sleep(for: .seconds(20))
            task.setTaskCompletedWithSnapshot(false)
        }
    }

    // MARK: The watch face

    private func statusChanged() {
        let now = Date()
        // With the last hours of readings, for the chart.
        let recent = flow.client.readings.filter { now.timeIntervalSince1970 - Double($0.at) < 3.5 * 3600 }
        if let snapshot = flow.client.facts.snapshot(readings: recent) {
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
            if let bluetooth = task as? WKBluetoothAlertRefreshBackgroundTask {
                stayForBluetooth(bluetooth)
                continue
            }
            if let refresh = task as? WKApplicationRefreshBackgroundTask {
                readInBackground(refresh)
                continue
            }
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
        guard buzz == .critical else { return device.play(buzz == .confirmed ? .success : .notification) }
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
