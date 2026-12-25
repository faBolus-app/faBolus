import ActivityKit
import Foundation
import os
import PhoneApp
import StatusContent

/// The glucose Live Activity through ActivityKit. iOS lets an app start one only from the foreground, so a
/// background update without one running waits for the next foreground. `LiveActivityPlan` decides which
/// listed card to keep, so an ended card iOS still shows never sits beside a new one.
@MainActor
final class LiveActivityHost: LiveActivityHosting {
    private var lastContent: LiveActivityContent?
    private var lastUpdate: Task<Void, Never>?
    private var startFailedAt: Date?
    private nonisolated static let log = Logger(subsystem: "com.fabolus.app", category: "LiveActivity")
    private let starts = StartTimes()

    private static var listed: [Activity<GlucoseActivityAttributes>] { Activity<GlucoseActivityAttributes>.activities }

    private static func isLive(_ activity: Activity<GlucoseActivityAttributes>) -> Bool {
        activity.activityState == .active || activity.activityState == .stale
    }

    var isRunning: Bool { Self.listed.contains(where: Self.isLive) }
    var anyListed: Bool { !Self.listed.isEmpty }

    private func plan(_ content: LiveActivityContent, appActive: Bool) -> LiveActivityPlan.Decision {
        let now = Date()
        return LiveActivityPlan.decide(
            Self.listed.map { .init(id: $0.id, isLive: Self.isLive($0), startedAt: starts.startedAt($0.id)) },
            appActive: appActive, busy: content.isBusy(now: now), now: now)
    }

    func isDue(_ content: LiveActivityContent, appActive: Bool) -> Bool {
        let plan = plan(content, appActive: appActive)
        return plan.finish != nil || (plan.start && mayStart)
    }

    /// Replacing one just failed, so it isn't tried again with every update. Only for one still showing: with none,
    /// each update tries, as the one made while the app launches can come too early for iOS.
    private var mayStart: Bool { startFailedAt.map { Date().timeIntervalSince($0) >= 5 } ?? true }

    func show(_ content: LiveActivityContent, staleDate: Date?, appActive: Bool) {
        let activities = Self.listed
        starts.keepOnly(activities.map(\.id))
        let plan = plan(content, appActive: appActive)
        let update = ActivityContent(state: content, staleDate: staleDate)
        if plan.start {
            // The cards it replaces go only once it has started, so one that can't leaves them as they were.
            if start(content, update) {
                if !plan.end.isEmpty {
                    NSLog("Live Activity: replaced %@", Self.describe(activities))
                    endNow(plan.end)
                }
            } else if let live = activities.first(where: Self.isLive) {
                self.update(live.id, content, update)
            }
            return
        }
        if !plan.end.isEmpty {
            NSLog("Live Activity: ending %@ of %@", plan.end, Self.describe(activities))
            endNow(plan.end)
        }
        if let id = plan.finish {
            NSLog("Live Activity: ending %@ before iOS does", id)
            finish(id, content.finished)
        } else if let id = plan.update {
            self.update(id, content, update)
        }
    }

    /// Whether one was started.
    private func start(_ content: LiveActivityContent, _ update: ActivityContent<LiveActivityContent>) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        do {
            let started = try Activity.request(attributes: GlucoseActivityAttributes(), content: update, pushType: nil)
            starts.record(started.id, at: Date())
            startFailedAt = nil
            lastContent = content
            NSLog("Live Activity: started %@", started.id)
            return true
        } catch {
            startFailedAt = Date()
            NSLog("Live Activity not started: %@", String(describing: error))
            return false
        }
    }

    private func update(_ id: String, _ content: LiveActivityContent, _ update: ActivityContent<LiveActivityContent>) {
        guard content != lastContent else { return }
        lastContent = content
        // Looked up again off the main actor: an `Activity` can't be handed across.
        let previous = lastUpdate
        lastUpdate = Task.detached {
            await previous?.value
            await Self.find(id)?.update(update)
            Self.log.info("updated \(id, privacy: .public)")
        }
    }

    /// Ends one but leaves it on the Lock Screen with its last picture, for as long as iOS allows (4 hours).
    private func finish(_ id: String, _ last: LiveActivityContent) {
        lastContent = nil
        let content = ActivityContent(state: last, staleDate: nil)
        let previous = lastUpdate
        lastUpdate = Task.detached {
            await previous?.value
            await Self.find(id)?.end(content, dismissalPolicy: .default)
        }
    }

    func flush() async { await lastUpdate?.value }

    func end() {
        lastContent = nil
        let ids = Self.listed.map(\.id)
        guard !ids.isEmpty else { return }
        NSLog("Live Activity: ending %@", ids)
        endNow(ids)
    }

    /// Ends each one and takes it off the screen at once, an ended card still showing included.
    private func endNow(_ ids: [String]) {
        Task.detached {
            for id in ids { await Self.find(id)?.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private static func describe(_ activities: [Activity<GlucoseActivityAttributes>]) -> String {
        activities.map { "\($0.id) \($0.activityState)" }.joined(separator: ", ")
    }

    private nonisolated static func find(_ id: String) -> Activity<GlucoseActivityAttributes>? {
        Activity<GlucoseActivityAttributes>.activities.first { $0.id == id }
    }
}

/// When this app started each Live Activity, which ActivityKit doesn't say, kept across launches so a card
/// nearing iOS's 8-hour end can be replaced after a relaunch too.
@MainActor
private final class StartTimes {
    private static let key = "liveActivityStartTimes"
    /// Read on first use, not when the app starts: before the phone's first unlock the settings read as empty,
    /// and a save from that would replace what was stored.
    private lazy var times: [String: Double] =
        UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Double] ?? [:]

    func startedAt(_ id: String) -> Date? { times[id].map(Date.init(timeIntervalSince1970:)) }

    func record(_ id: String, at date: Date) {
        times[id] = date.timeIntervalSince1970
        save()
    }

    /// Forgets the ones iOS no longer lists.
    func keepOnly(_ ids: [String]) {
        let kept = times.filter { ids.contains($0.key) }
        guard kept.count != times.count else { return }
        times = kept
        save()
    }

    private func save() { UserDefaults.standard.set(times, forKey: Self.key) }
}
