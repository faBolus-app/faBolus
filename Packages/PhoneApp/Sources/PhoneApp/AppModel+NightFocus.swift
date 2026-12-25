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

    /// Whether faBolus's quiet mode is on: turned on by hand, or by a Focus asking for it when quiet mode
    /// follows a Focus.
    public var isQuiet: Bool {
        settings.quietNow
            || (settings.quietFollowsFocus && NightFocus.saved(environment.settingsDefaults).quietAlerts)
    }

    /// Whether faBolus can send a notification of `category` at all under `policy`: it is on, and for the
    /// bedtime check a trigger is on too. Where it can't, whether it alerts while quiet doesn't matter, and the
    /// Alert while quiet switch is shown greyed out (its saved choice kept).
    public func sends(_ category: NotificationBroker.Category, policy: AlertPolicy) -> Bool {
        guard policy.notifies(category, ceiling: alertEscalationCeiling) else { return false }
        return category != .bedtimeCheck || settings.bedtimeCheck.isOn
    }

    /// Tells the alerts when quiet mode turns on or off.
    func applyQuiet() {
        let quiet = isQuiet
        guard quiet != toldQuiet else { return }
        toldQuiet = quiet
        toAlerts.send { [alerts] in await alerts.quietChanged(quiet) }
    }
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
