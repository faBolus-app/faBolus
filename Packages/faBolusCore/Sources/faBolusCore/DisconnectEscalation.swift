import Foundation

/// The "Pump disconnected" schedule (pure).
///
/// When the pump stops being reachable, the app schedules the first notice at the delay the user chose
/// (`AlertPolicy.PumpDisconnectDelay`) and two follow-ups at 15 and 30 minutes after the drop, with
/// stronger copy that tells the user to use the pump's own buttons. Each is an OS-scheduled notification,
/// so it fires while the app is suspended, and all of them are withdrawn when the pump reconnects. A
/// follow-up at or before the first notice is left out, so the first notice is never preceded or
/// duplicated by one. The ladder is finite on purpose: a notification that nagged forever would train
/// the user to ignore it.
///
/// Notification-only: nothing here blocks, delays or affects a dose or a pump command.
public enum DisconnectEscalation {

    /// One scheduled notice: fire `afterSeconds` past the drop, with this copy. `id` is the notification
    /// identifier, distinct per step so no step replaces another.
    public struct Step: Equatable, Sendable {
        public let id: String
        public let afterSeconds: TimeInterval
        public let title: String
        /// Every step tells the user to use the pump's own buttons, the one thing they can do while the
        /// app can't reach the pump.
        public let body: String
        public init(id: String, afterSeconds: TimeInterval, title: String, body: String) {
            self.id = id
            self.afterSeconds = afterSeconds
            self.title = title
            self.body = body
        }
    }

    /// The instruction every notice carries, in the paired pump's words: a pump with its own screen is used by
    /// its buttons meanwhile; one without (a Mobi) can only be brought back in reach.
    public static func instruction(_ wording: PumpWording = .ownScreen) -> String { wording.whileDisconnected }

    /// The instruction for a pump with its own screen.
    public static let pumpButtonsInstruction = instruction()

    /// The first notice's identifier.
    public static let firstNoticeId = "safety.pumpDisconnect"

    /// The first notice, at the user's delay.
    public static func firstNotice(afterSeconds: TimeInterval, wording: PumpWording = .ownScreen) -> Step {
        Step(
            id: firstNoticeId, afterSeconds: afterSeconds, title: "Pump disconnected",
            body: "faBolus lost the connection to your pump. \(instruction(wording))")
    }

    /// The follow-ups, by ascending `afterSeconds`. Timings are the old app's (owner-vetoable starting
    /// points, not clinical constants).
    public static let steps = followUps()

    /// The follow-ups in the paired pump's words.
    public static func followUps(_ wording: PumpWording = .ownScreen) -> [Step] {
        [
            Step(
                id: "safety.pumpDisconnect.escalation.15m",
                afterSeconds: 15 * 60,
                title: "Pump still disconnected",
                body: "faBolus still can't reach your pump (15 min). \(instruction(wording))"),
            Step(
                id: "safety.pumpDisconnect.escalation.30m",
                afterSeconds: 30 * 60,
                title: wording.disconnectedActTitle,
                body: "faBolus has been unable to reach your pump for 30 minutes. \(instruction(wording))")
        ]
    }

    /// Every identifier the schedule can use, for withdrawal on reconnect.
    public static var allIds: [String] { [firstNoticeId] + steps.map(\.id) }

    /// The notices for a drop with the user's delay: the first notice, then each follow-up that comes
    /// after it. Empty for `never`.
    public static func schedule(delay: AlertPolicy.PumpDisconnectDelay, wording: PumpWording = .ownScreen) -> [Step] {
        guard let first = delay.seconds else { return [] }
        return [firstNotice(afterSeconds: first, wording: wording)]
            + followUps(wording).filter { $0.afterSeconds > first }
    }
}
