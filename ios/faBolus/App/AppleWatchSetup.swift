import Foundation
import Observation
import PhoneApp
import UIKit
import WatchLink
#if APPLE_WATCH
import AppleWatchTransport
import Connectivity
import RemoteProtocol
#endif

/// The Apple Watch's end of the phone app: its transport, and whether the watch and the app on it are there. `nil` in a
/// build without the watch app. There's nothing to pair: iOS joins this app only to its own copy on the paired watch.
@MainActor @Observable
final class AppleWatchSetup {
    /// How far the watch has got, for Settings.
    enum Stage: Equatable {
        case noWatch, notInstalled
        /// The app is on the watch; `open` while it's in front there.
        case installed(open: Bool)
    }

    #if APPLE_WATCH
    static let isInThisBuild = true
    var transport: (any WatchTransport)? { watch }
    private let watch: AppleWatchTransport

    static func make() -> AppleWatchSetup? { UIDevice.current.userInterfaceIdiom == .phone ? AppleWatchSetup() : nil }

    private init() {
        let awake = BriefBackgroundTime(name: "Apple Watch message")
        watch = AppleWatchTransport(session: SystemConnectivity(), stayAwake: { awake.extend() })
    }

    /// What the watch's end takes from the app's state: the readings for its chart, the user's night, and what it may read of
    /// Dexcom's by itself.
    func follow(_ model: AppModel) {
        watch.recentReadings = { [weak model] in
            (model?.recentGlucose(hours: 3) ?? []).map {
                .init(at: Int($0.date.timeIntervalSince1970), mgdl: $0.mgdl)
            }
        }
        watch.night = { [weak model] in model.map { NightHours(start: $0.usualNight.start, end: $0.usualNight.end) } }
        lendDexcom(from: model)
    }

    /// Tells the watch what it may read of Dexcom's, now and whenever that changes: with the Share sign-in while the user
    /// lends it, and without once they don't.
    private func lendDexcom(from model: AppModel) {
        let revision = withObservationTracking {
            model.settings.appleWatchDexcom.revision
        } onChange: { [weak self] in
            // Told before the change is made.
            Task { @MainActor in self?.lendDexcom(from: model) }
        }
        guard revision > 0 else { return }
        watch.dexcomAccess = DexcomAccess(
            revision: revision,
            account: model.dexcomForWatch.map {
                .init(username: $0.username, password: $0.password, server: $0.region.server.rawValue)
            }, readsSensor: model.settings.appleWatchDexcom.readsSensor,
            accountRevision: model.settings.appleWatchDexcom.accountRevision)
    }

    var stage: Stage {
        let state = watch.state
        guard state.activated, state.paired else { return .noWatch }
        return state.installed ? .installed(open: state.reachable) : .notInstalled
    }
    #else
    static let isInThisBuild = false
    var transport: (any WatchTransport)? { nil }
    let stage: Stage

    static func make() -> AppleWatchSetup? { nil }
    func follow(_ model: AppModel) {}

    /// For a page's snapshot, in a build with no watch app.
    init(stage: Stage) { self.stage = stage }
    #endif
}

/// Keeps the app running a little longer once a message from the watch has woken it: what it asked for has only begun, and
/// iOS may suspend the app as soon as the message is answered. The pump link holds time of its own from the first request
/// it sends.
@MainActor
private final class BriefBackgroundTime {
    private let name: String
    private var task = UIBackgroundTaskIdentifier.invalid
    private var end: DispatchWorkItem?
    static let seconds: TimeInterval = 15

    init(name: String) { self.name = name }

    func extend() {
        if task == .invalid {
            task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.finish() }
        }
        end?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        end = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds, execute: work)
    }

    private func finish() {
        end?.cancel()
        end = nil
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
