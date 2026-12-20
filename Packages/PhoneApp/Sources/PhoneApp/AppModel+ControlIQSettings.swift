import Foundation
import faBolusCore

/// How a save of Control-IQ's settings went, in faBolus's words.
public struct ControlIQSettingsResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// The write reached the pump, whatever it answered; false when a check or the policy stopped the save first.
    public let sent: Bool
    /// Control-IQ's settings as the read after the write reported them; nil with no write, or when that read didn't
    /// come back whole. The app's mirrored pump state can lag this.
    public let settings: ControlIQSettings?

    public init(succeeded: Bool, message: String, sent: Bool = true, settings: ControlIQSettings? = nil) {
        self.succeeded = succeeded
        self.message = message
        self.sent = sent
        self.settings = settings
    }
}

// MARK: - Control-IQ settings

extension AppModel {
    /// Control-IQ is turned on or off, and its weight and total daily insulin set, from the phone: a pump managed
    /// that way. Never a t:slim, whose Control-IQ is set on its own screen.
    public var offersControlIQSettings: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.controlIQSettings)
    }

    /// Control-IQ's settings as the pump reported them in a whole ControlIQInfo reply within the settings window;
    /// nil before one, or once it is older, as every other Control-IQ read here is: the screen then shows them
    /// as not read and builds no change, so no save's mask or values come from a copy the pump may have moved on
    /// from (a drop, short replies, a read-back that failed).
    public var controlIQSettings: ControlIQSettings? {
        pump.controlIQSettings?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    /// The active profile is complete enough for Control-IQ, from the last read of every profile; nil before the
    /// profiles are read.
    public var activeProfileCompleteForControlIQ: Bool? {
        personalProfiles.map { $0.first(where: \.isActive)?.isComplete == true }
    }

    /// Sends a change of Control-IQ's settings through the policy, then says how it went from the pump's answer and
    /// the read after it: what the pump has, never what was asked for.
    public func saveControlIQSettings(_ change: ControlIQSettingsChange) async -> ControlIQSettingsResult {
        guard offersControlIQSettings,
            AccessPolicy.evaluate(.editControlIQSettings, surface: .phoneUI, context: access).allowed
        else { return ControlIQSettingsResult(succeeded: false, message: ControlIQSettingsCopy.notSent, sent: false) }
        let write = await session.setControlIQSettings(change)
        if let refusal = write.refusal {
            return ControlIQSettingsResult(
                succeeded: false, message: ControlIQSettingsCopy.refusal(refusal) ?? ControlIQSettingsCopy.notSent,
                sent: false)
        }
        return Self.controlIQSettingsResult(write)
    }

    /// The words for each way the write can end. A refusal names the pump's reasons where its reply gave any.
    static func controlIQSettingsResult(_ write: ControlIQSettingsWrite) -> ControlIQSettingsResult {
        switch write.outcome {
        case .accepted:
            return ControlIQSettingsResult(
                succeeded: true, message: ControlIQSettingsCopy.saved(write.reported), settings: write.reported)
        case .refused:
            return ControlIQSettingsResult(
                succeeded: false, message: ControlIQSettingsCopy.pumpRefused(write.pumpRefusal),
                settings: write.reported)
        case .unconfirmed:
            return ControlIQSettingsResult(
                succeeded: false, message: ControlIQSettingsCopy.unconfirmed, settings: write.reported)
        case .notSent:
            // With no refusal of its own, the session's checks held the save back (the pump out of reach, a bolus
            // it follows or a dose being prepared, another save).
            let message = write.refusal.flatMap(ControlIQSettingsCopy.refusal) ?? ControlIQSettingsCopy.notSentBusy
            return ControlIQSettingsResult(succeeded: false, message: message, sent: false)
        }
    }
}
