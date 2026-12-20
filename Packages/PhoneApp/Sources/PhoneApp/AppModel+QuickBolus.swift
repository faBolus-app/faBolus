import Foundation
import faBolusCore

/// How a save of the quick bolus settings went, in faBolus's words.
public struct QuickBolusResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
    /// The write reached the pump, whatever it answered; false when a check or the policy stopped the save first.
    public let sent: Bool
    /// The quick bolus settings as the read after the write reported them; nil with no write, or when that read
    /// didn't come back whole. The app's mirrored pump state can lag this.
    public let settings: QuickBolusSettings?

    public init(succeeded: Bool, message: String, sent: Bool = true, settings: QuickBolusSettings? = nil) {
        self.succeeded = succeeded
        self.message = message
        self.sent = sent
        self.settings = settings
    }
}

// MARK: - Quick bolus

extension AppModel {
    /// The pump's quick bolus is set from the phone: a pump managed that way. Never a t:slim, whose quick bolus is
    /// set on its own screen.
    public var offersQuickBolus: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.quickBolus)
    }

    /// The quick bolus settings as the pump last reported them; nil before a whole PumpGlobals reply.
    public var quickBolusSettings: QuickBolusSettings? { pump.quickBolus?.value }

    /// The quick bolus settings from a report received at `since` or later; nil otherwise. The quick bolus screen
    /// edits only these, as the alerts screens edit only a reading taken since they opened: a copy kept from before
    /// a drop may no longer be the pump's, and a save's mask worked out against it would leave out what changed.
    public func quickBolusSettings(readSince since: Date) -> QuickBolusSettings? {
        guard let read = pump.quickBolus, read.receivedAt >= since else { return nil }
        return read.value
    }

    /// The segment of the active profile running now has a carb ratio, by the pump's clock and the last read of
    /// every profile; nil before the profiles or the pump's clock are read. The screen's early word only: a save
    /// in grams checks again against profiles read fresh.
    public var activeSegmentHasCarbRatio: Bool? {
        guard let profiles = personalProfiles, let minute = pumpDisplay(now: now).pumpMinuteOfDay else { return nil }
        guard let active = profiles.first(where: \.isActive) else { return false }
        return QuickBolus.activeSegment(of: active, at: minute)?.carbRatio != nil
    }

    /// The pump's settings screen or the quick bolus screen opened: the settings are read now, so the row and the
    /// screen show what the pump has. Returns whether a whole read came back.
    @discardableResult
    public func refreshQuickBolusSettings() async -> Bool {
        guard offersQuickBolus else { return false }
        return await session.readQuickBolusSettings() != nil
    }

    /// Sends a change of the quick bolus settings through the policy, then says how it went from the pump's answer
    /// and the read after it: what the pump has, never what was asked for. Dose path: these settings turn on a
    /// bolus from the pump's button and size each press.
    public func saveQuickBolus(_ change: QuickBolusChange) async -> QuickBolusResult {
        guard offersQuickBolus, AccessPolicy.evaluate(.editQuickBolus, surface: .phoneUI, context: access).allowed
        else { return QuickBolusResult(succeeded: false, message: QuickBolusCopy.notSent, sent: false) }
        let write = await session.setQuickBolus(change)
        if let refusal = write.refusal {
            return QuickBolusResult(
                succeeded: false, message: QuickBolusCopy.refusal(refusal) ?? QuickBolusCopy.notSent, sent: false)
        }
        return Self.quickBolusResult(write)
    }

    /// The words for each way the write can end, from the read after it, never from the app's mirrored pump state,
    /// which can lag that read. Saved only with the pump's settings read back after it.
    static func quickBolusResult(_ write: QuickBolusWrite) -> QuickBolusResult {
        switch write.outcome {
        case .accepted:
            guard let reported = write.reported else {
                return QuickBolusResult(succeeded: false, message: QuickBolusCopy.unconfirmed)
            }
            return QuickBolusResult(succeeded: true, message: QuickBolusCopy.saved(reported), settings: reported)
        case .refused:
            return QuickBolusResult(succeeded: false, message: QuickBolusCopy.notSaved, settings: write.reported)
        case .unconfirmed:
            return QuickBolusResult(succeeded: false, message: QuickBolusCopy.unconfirmed, settings: write.reported)
        case .notSent:
            // With no refusal of its own, the session's checks held the save back (the pump out of reach, a bolus
            // it follows or a dose being prepared, another save).
            let message = write.refusal.flatMap(QuickBolusCopy.refusal) ?? QuickBolusCopy.notSentBusy
            return QuickBolusResult(succeeded: false, message: message, sent: false)
        }
    }
}
