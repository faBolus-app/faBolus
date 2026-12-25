import Alerts
import Foundation
import faBolusCore

// MARK: - The Focus filter and quiet mode

extension AppModel {
    /// Follows the faBolus Focus filter (`NightFocus`) while the app runs: the bedtime check's Focus trigger, quiet
    /// mode, Control-IQ's Exercise and Sleep, and the pump's sounds. The Hue lights follow it themselves. Called once,
    /// at the end of the launch.
    func followNightFocus() {
        nightFocusChanged()
        tasks.append(
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: NightFocus.changed) {
                    guard let self else { return }
                    // A change comes from iOS too: what it asks for now is known as of now.
                    self.focusFilterReadAt = self.now
                    self.nightFocusChanged()
                }
            })
        tasks.append(
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: NightFocus.read) {
                    guard let self else { return }
                    self.focusFilterReadAt = self.now
                    self.controlIQFocusChanged()
                    self.pumpSoundsFocusChanged()
                }
            })
    }

    /// Quiet mode first: a Focus that starts both the check and quiet mode posts the check's notice as quiet
    /// mode says, alerting only if the bedtime check is let alert while quiet.
    func nightFocusChanged() {
        applyQuiet()
        bedtimeEvent(.focus(NightFocus.saved(environment.settingsDefaults).bedtimeCheck))
        controlIQFocusChanged()
        pumpSoundsFocusChanged()
    }

    /// Whether faBolus's quiet mode is on: turned on by hand and not yet ended, or by a Focus asking for it when
    /// quiet mode follows a Focus.
    public var isQuiet: Bool { quietReason != nil }

    /// Quiet mode was turned on by hand and hasn't ended, whatever a Focus asks: what the Quiet now switch shows, as it
    /// goes on once the Focus ends.
    public var quietSetByHand: Bool { settings.quietNow && (settings.quietUntil.map { now < $0 } ?? true) }

    /// Why quiet mode is on, or nil while it is off. A Focus comes first: with both, ending the one turned on by hand
    /// would change nothing.
    public var quietReason: QuietReason? {
        if settings.quietFollowsFocus && focusAsksForQuiet { return .focus }
        guard quietSetByHand else { return nil }
        return .byHand(until: settings.quietUntil)
    }

    /// Turns quiet mode on until `end`, or until it is turned off.
    public func turnOnQuiet(until end: Date?) {
        settings.quietUntil = end
        settings.quietNow = true
        applyQuiet()
    }

    /// Turns off quiet mode turned on by hand. One a Focus asks for lasts as long as the Focus.
    public func turnOffQuiet() {
        settings.quietNow = false
        settings.quietUntil = nil
        applyQuiet()
    }

    /// The wake time to offer as quiet mode's end.
    public var quietWakeTime: QuietWakeTime {
        QuietWakeTime(
            sleepSchedules: pump.sleepSchedules?.value, settings: settings.bedtimeCheck, now: now,
            calendar: BedtimeWording().calendar)
    }

    /// The next time the clock shows `picked`'s hour and minute: a time picked for quiet mode's end has no day.
    public func nextTime(of picked: Date) -> Date {
        let calendar = BedtimeWording().calendar
        let time = calendar.dateComponents([.hour, .minute], from: picked)
        return BedtimePlanner.next((time.hour ?? 0) * 60 + (time.minute ?? 0), after: now, calendar: calendar)
    }

    /// Whether faBolus can send a notification of `category` at all under `policy`: it is on, and for the
    /// bedtime check a trigger is on too. Where it can't, whether it alerts while quiet doesn't matter, and the
    /// Alert while quiet switch is shown greyed out (its saved choice kept).
    public func sends(_ category: NotificationBroker.Category, policy: AlertPolicy) -> Bool {
        guard policy.notifies(category, ceiling: alertEscalationCeiling) else { return false }
        return category != .bedtimeCheck || settings.bedtimeCheck.isOn
    }

    /// Tells the alerts when quiet mode turns on or off, and when it ends by itself: they judge the time too, as no
    /// timer runs while iOS has the app suspended. Clears one whose end has passed.
    func applyQuiet() {
        let asks = NightFocus.saved(environment.settingsDefaults).quietAlerts
        if asks != focusAsksForQuiet { focusAsksForQuiet = asks }
        if settings.quietNow, let end = settings.quietUntil, end <= now {
            settings.quietNow = false
            settings.quietUntil = nil
        }
        publishControls()
        let quiet: ToldQuiet
        switch quietReason {
        case nil: quiet = ToldQuiet(on: false, until: nil)
        case .focus: quiet = ToldQuiet(on: true, until: nil)
        case .byHand(let end): quiet = ToldQuiet(on: true, until: end)
        }
        guard quiet != toldQuiet else { return }
        toldQuiet = quiet
        toAlerts.send { [alerts] in await alerts.quietChanged(quiet.on, until: quiet.until) }
    }
}

/// Why faBolus's quiet mode is on.
public enum QuietReason: Sendable, Hashable {
    /// The user, or a Shortcut of theirs, turned it on, until a time or until it is turned off.
    case byHand(until: Date?)
    /// A Focus whose faBolus filter asks for it is on.
    case focus
}

/// Quiet mode as the alerts were told it.
struct ToldQuiet: Equatable {
    var on: Bool
    var until: Date?
}

/// Hands work to another actor in the order it was asked for: each piece starts once the one before it has
/// finished, so a later value never overtakes an earlier one on its way there.
@MainActor
final class OrderedHandOff {
    private var last: Task<Void, Never>?

    func send(_ work: @escaping @Sendable () async -> Void) {
        last = Task { [previous = last] in
            await previous?.value
            await work()
        }
    }
}
