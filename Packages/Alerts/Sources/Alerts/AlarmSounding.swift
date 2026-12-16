// The AlarmKit alarm, its Stop button handed back to the alert pipeline, and the in-app sound fallback are
// adapted from Loop's CriticalAlertAlarmScheduler and CriticalAlertAudioPlayer (LoopKit/Loop `66a153d`,
// Loop/Managers/Alerts/CriticalAlertAlarmScheduler.swift and CriticalAlertAudioPlayer.swift), Copyright ©
// LoopKit Authors, MIT License.

import CryptoKit
import Foundation
import faBolusCore

#if os(iOS)
import AVFoundation
import AppIntents
import AudioToolbox
#endif

#if canImport(AlarmKit) && os(iOS)
import ActivityKit
import AlarmKit
import SwiftUI
#endif

/// What sounds an alarm past its notification: an iOS alarm (AlarmKit) or the app's own sound. The scheduler
/// starts one when it adds a request that repeats until acknowledged with one of those channels, and stops it
/// when that request is removed, so every path that withdraws the repeat (an acknowledgement, the alert
/// ending, the user turning it off) stops the sound too.
public protocol AlarmSounding: Sendable {
    /// Whether the app can play its own alarm sound.
    var canPlaySound: Bool { get }
    /// Whether the app may schedule iOS alarms.
    func authorization() async -> NotificationPermission.Alarms
    /// Ask for permission to schedule iOS alarms, if not asked yet.
    func requestAuthorization() async
    /// Sound `request` (a repeat, with channel `.alarm` or `.sound`) until stopped.
    func start(_ request: AlertRequest, now: Date) async
    /// Stop whatever these identifiers are sounding. Identifiers sounding nothing are ignored.
    func stop(identifiers: [String]) async
    func stopAll() async
}

/// A notification center with the alarms that sound past it: it starts an alarm when it adds a repeat whose
/// channel is an iOS alarm or the app's sound, and stops it when that repeat is removed or replaced by one
/// that doesn't sound, so an acknowledgement, the alert ending or the user turning it off stops every channel.
public struct AlarmingScheduler: NotificationScheduling {
    let notifications: any NotificationScheduling
    let alarms: any AlarmSounding

    public init(notifications: any NotificationScheduling, alarms: any AlarmSounding) {
        self.notifications = notifications
        self.alarms = alarms
    }

    public func add(_ request: AlertRequest, now: Date) async throws {
        // The alarm first: it sounds even when iOS refuses the notification (notifications turned off).
        if request.repeatsFor != nil, request.channel == .alarm || request.channel == .sound {
            await alarms.start(request, now: now)
        } else if request.repeatsFor != nil {
            await alarms.stop(identifiers: [request.identifier])
        }
        // A repeat set not to repeat has no notification of its own: the one it repeats has already come.
        if request.repeatsFor != nil, request.repeatInterval == nil {
            await notifications.remove(identifiers: [request.identifier])
            return
        }
        try await notifications.add(request, now: now)
    }

    public func remove(identifiers: [String]) async {
        await alarms.stop(identifiers: identifiers)
        await notifications.remove(identifiers: identifiers)
    }

    public func removeAll() async {
        await alarms.stopAll()
        await notifications.removeAll()
    }

    public func permission() async -> NotificationPermission {
        var permission = await notifications.permission()
        permission.alarms = await alarms.authorization()
        permission.inAppSound = alarms.canPlaySound
        return permission
    }

    public func requestAlarmAuthorization() async {
        await alarms.requestAuthorization()
    }
}

/// The one alarm sound, bundled with the app as a short IMA4 `.caf` at the bundle's root: the format a
/// notification sound needs, which a Critical Alert and an AlarmKit alarm also play by name, so every channel
/// sounds the same.
public enum AlarmSound {
    public static let fileName = "faBolusAlarm.caf"

    /// The AlarmKit alarm's identity for a request: derived from its identifier, so an alarm a previous
    /// process scheduled is still found and stopped after a relaunch, with nothing saved.
    public static func alarmID(for identifier: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("faBolus.alarm." + identifier).utf8)).prefix(16))
        // A version 5 (name-based) UUID's version and variant bits.
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9],
                bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}

/// Hands an acknowledgement made outside the app's model (Stop on an iOS alarm, which iOS runs as an intent in
/// the app's process with no reference to the model) to whoever registers. One that arrives before then (iOS
/// relaunched the app to run the intent) waits and is handed over on registration.
@MainActor
public final class AlarmAcknowledgements {
    public static let shared = AlarmAcknowledgements()
    private init() {}

    private var handler: (@MainActor (String) async -> Void)?
    private var pending: [String] = []

    public func setHandler(_ handler: @escaping @MainActor (String) async -> Void) {
        self.handler = handler
        let queued = pending
        pending = []
        Task { for identifier in queued { await handler(identifier) } }
    }

    public func acknowledge(_ identifier: String) async {
        if let handler { await handler(identifier) } else { pending.append(identifier) }
    }
}

#if os(iOS)
/// `AlarmSounding` on a phone: an AlarmKit alarm where iOS allows one (iOS 26 and later, authorized), else
/// the app's own sound.
public struct PhoneAlarms: AlarmSounding {
    public init() {}

    public var canPlaySound: Bool { true }

    public func authorization() async -> NotificationPermission.Alarms {
        #if canImport(AlarmKit)
        if #available(iOS 26, *) {
            switch AlarmManager.shared.authorizationState {
            case .notDetermined: return .notDetermined
            case .denied: return .denied
            case .authorized: return .authorized
            @unknown default: return .denied
            }
        }
        #endif
        return .unavailable
    }

    public func requestAuthorization() async {
        #if canImport(AlarmKit)
        guard #available(iOS 26, *), AlarmManager.shared.authorizationState == .notDetermined else { return }
        do { _ = try await AlarmManager.shared.requestAuthorization() } catch {
            alertsLog.error("alarm permission not asked: \(String(describing: error), privacy: .public)")
        }
        #endif
    }

    public func start(_ request: AlertRequest, now: Date) async {
        await AlarmPlayer.shared.start(request, now: now)
    }

    public func stop(identifiers: [String]) async {
        await AlarmPlayer.shared.stop(identifiers: identifiers)
    }

    public func stopAll() async {
        await AlarmPlayer.shared.stopAll()
    }
}

/// Runs the alarms on the main actor, where AVFoundation's session and AlarmKit's manager are used.
@MainActor
final class AlarmPlayer {
    static let shared = AlarmPlayer()

    /// What each identifier is sounding with the app's own sound.
    private var sounding: Set<String> = []
    private let sound = InAppAlarmSound()

    func start(_ request: AlertRequest, now: Date) async {
        // A repeat posted again replaces what it was sounding, on whichever channel.
        await stop(identifiers: [request.identifier])
        if request.channel == .alarm, await scheduleAlarm(request, now: now) { return }
        // An alarm iOS no longer allows (permission withdrawn since the alert was judged), or one it refused
        // to schedule, sounds in the app rather than not at all.
        sounding.insert(request.identifier)
        sound.play(every: request.repeatInterval, from: request.fireDate ?? now)
    }

    func stop(identifiers: [String]) async {
        for identifier in identifiers { cancelAlarm(identifier) }
        sounding.subtract(identifiers)
        if sounding.isEmpty { sound.stop() }
    }

    func stopAll() async {
        #if canImport(AlarmKit)
        if #available(iOS 26, *) {
            // Every alarm the app has is one of these: faBolus schedules no other kind.
            for alarm in (try? AlarmManager.shared.alarms) ?? [] { try? AlarmManager.shared.cancel(id: alarm.id) }
        }
        #endif
        sounding = []
        sound.stop()
    }

    /// Schedules an iOS alarm for `request`. Returns whether it was scheduled.
    private func scheduleAlarm(_ request: AlertRequest, now: Date) async -> Bool {
        #if canImport(AlarmKit)
        guard #available(iOS 26, *), AlarmManager.shared.authorizationState == .authorized else { return false }
        let id = AlarmSound.alarmID(for: request.identifier)
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: request.title))
        } else {
            alert = AlarmPresentation.Alert(
                title: LocalizedStringResource(stringLiteral: request.title),
                stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle"))
        }
        let attributes = AlarmAttributes<FaBolusAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert), tintColor: .red)
        // A fixed alarm at a time that has passed never rings, so "now" is a couple of seconds ahead.
        let at = max(request.fireDate ?? now, now).addingTimeInterval(2)
        let configuration = AlarmManager.AlarmConfiguration<FaBolusAlarmMetadata>.alarm(
            schedule: .fixed(at), attributes: attributes,
            stopIntent: AlarmStopIntents.make?(AlertEngine.repeatedIdentifier(request.identifier)),
            sound: .named(AlarmSound.fileName))
        do {
            _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
            return true
        } catch {
            alertsLog.error(
                "\(request.identifier, privacy: .public) alarm not scheduled: \(String(describing: error), privacy: .public)"
            )
            return false
        }
        #else
        return false
        #endif
    }

    private func cancelAlarm(_ identifier: String) {
        #if canImport(AlarmKit)
        guard #available(iOS 26, *) else { return }
        let id = AlarmSound.alarmID(for: identifier)
        // Stop ends a ringing alarm and cancel removes a scheduled one; it may be either, or gone.
        try? AlarmManager.shared.stop(id: id)
        try? AlarmManager.shared.cancel(id: id)
        #endif
    }
}

#if canImport(AlarmKit)
/// Carries nothing: the alarm is alert-only, with no countdown or Live Activity of its own.
@available(iOS 26, *)
struct FaBolusAlarmMetadata: AlarmMetadata {}
#endif

/// Makes the intent iOS runs when the user stops an alarm: the app's, which hands the identifier to
/// `AlarmAcknowledgements`. An intent has to live in the app target for iOS to find it.
@MainActor
public enum AlarmStopIntents {
    public static var make: ((String) -> any LiveActivityIntent)?
}

/// The app's own alarm sound, for a build or phone where neither a Critical Alert nor an iOS alarm is
/// allowed. It plays through the mute switch and Focus, at the phone's volume, only while iOS lets the app
/// run: a burst with vibration, again every repeat until stopped, or once when it doesn't repeat.
@MainActor
final class InAppAlarmSound {
    /// How long each burst lasts.
    static let burst: TimeInterval = 30
    /// Vibration is the part that still reaches someone with the volume down; a pulse is short, so it repeats.
    static let vibrationInterval: TimeInterval = 2

    private var task: Task<Void, Never>?
    private var player: AVAudioPlayer?
    /// When the running loop started (or starts) sounding.
    private var startsAt: Date?
    /// The running loop's spacing; `nil` while it plays its one burst.
    private var interval: TimeInterval?

    /// Sounds from `start`, then every `interval`, or once with none. One already due by then keeps going as
    /// it is, so a later alarm never holds back one already ringing.
    func play(every interval: TimeInterval?, from start: Date) {
        // A loop that plays once doesn't stand in for one that repeats: the repeating one takes over.
        if task != nil, let startsAt, startsAt <= start, self.interval != nil || interval == nil { return }
        stop()
        startsAt = start
        self.interval = interval
        task = Task { [weak self] in
            let wait = start.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            while !Task.isCancelled {
                self?.startPlayer()
                var elapsed: TimeInterval = 0
                while elapsed < Self.burst, !Task.isCancelled {
                    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                    try? await Task.sleep(for: .seconds(Self.vibrationInterval))
                    elapsed += Self.vibrationInterval
                }
                self?.stopPlayer()
                guard let interval else { break }
                try? await Task.sleep(for: .seconds(max(0, interval - Self.burst)))
            }
            // Its one burst played: nothing is ringing, so the next alarm starts its own. A cancelled loop was
            // already cleared by `stop`, and may have been replaced.
            if !Task.isCancelled { self?.finished() }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        startsAt = nil
        interval = nil
        stopPlayer()
    }

    private func finished() {
        task = nil
        startsAt = nil
        interval = nil
    }

    private func startPlayer() {
        let name = (AlarmSound.fileName as NSString).deletingPathExtension
        guard let url = Bundle.main.url(forResource: name, withExtension: "caf") else {
            alertsLog.error("alarm sound missing from the bundle")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            // Playback ignores the mute switch and Focus. It must mix: iOS refuses to activate a session that
            // interrupts others from the background, where an alarm usually comes.
            try session.setCategory(.playback, mode: .default, options: [.duckOthers, .mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.numberOfLoops = -1
            player.volume = 1
            guard player.play() else {
                alertsLog.error("alarm sound didn't start")
                try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                return
            }
            self.player = player
        } catch {
            alertsLog.error("alarm sound failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func stopPlayer() {
        guard let player else { return }
        player.stop()
        self.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}
#endif
