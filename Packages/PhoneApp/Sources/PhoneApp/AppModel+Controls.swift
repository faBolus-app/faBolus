import Foundation
import StatusContent
import faBolusCore

// MARK: - The controls outside the app

extension AppModel {
    /// Quiet mode, and Exercise and Sleep, as the controls show them.
    var controlsState: ControlsState {
        var until: Date?
        if case .byHand(let end) = quietReason { until = end }
        return ControlsState(isQuiet: isQuiet, quietUntil: until, activities: controlsActivities)
    }

    private var controlsActivities: ControlsState.Activities {
        guard offersControlIQActivities else { return .notOnThisPump }
        guard settings.controlIQFollowsFocus else { return .notAllowed }
        let window = freshness.settingsStatusStaleAfter
        guard let report = pump.controlIQ, let current = report.valueIfFresh(within: window, now: now) else {
            return .notKnown
        }
        return .reported(current.activity, until: report.agedFrom.addingTimeInterval(window))
    }

    /// Saves what the controls show, and has iOS draw them again when that changed: a report that only repeats the last is
    /// no change, and one gone old is.
    func publishControls() {
        guard started else { return }
        let state = controlsState
        guard state != savedControls else { return }
        environment.statusStore.saveControls(state)
        savedControls = state
        let shown = StatusControl.allCases.map { state.shown($0, at: now) }
        guard shown != shownControls else { return }
        shownControls = shown
        environment.reloadControls()
    }

    /// A control's switch. Quiet mode lasts until the wake time, as the Shortcuts action does unless told otherwise. Exercise
    /// and Sleep go the way a Shortcut's do: only where that is allowed, sent once or not at all, in the logbook, and with a
    /// notice when it failed.
    public func setControl(_ control: StatusControl, on: Bool) async throws {
        switch control {
        case .quiet:
            if on { await turnOnQuietUntilWake() } else { turnOffQuiet() }
        case .exercise: try await setActivity(.exercise, on: on)
        case .sleep: try await setActivity(.sleep, on: on)
        }
        publishControls()
    }

    private func setActivity(_ activity: ControlIQSwitch, on: Bool) async throws {
        let result = await runControlIQShortcut(activity, on: on, origin: .control)
        publishControls()
        guard result.succeeded else { throw StatusControlActions.Failure.refused(result.message) }
    }

    /// Quiet at once, by what is known. A run that launched the app then gives the pump a few seconds to say when its Sleep
    /// schedule ends, which isn't kept between launches.
    /// - Returns: when quiet mode ends; `nil` when it was turned off, or on for longer, meanwhile.
    @discardableResult public func turnOnQuietUntilWake() async -> Date? {
        await turnOnQuietUntilWake { try? await Task.sleep(for: .seconds(1)) }
    }

    func turnOnQuietUntilWake(aSecond: () async -> Void) async -> Date? {
        let first = quietWakeTime.date
        turnOnQuiet(until: first)
        for _ in 0..<10 where pump.sleepSchedules == nil && isAwaitingFirstPumpRead { await aSecond() }
        // Turned off or changed while this waited: that stands.
        guard settings.quietNow, settings.quietUntil == first else { return nil }
        let end = quietWakeTime.date
        if end != first { turnOnQuiet(until: end) }
        return end
    }
}
