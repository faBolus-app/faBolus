import Foundation

/// What to do with the Live Activities iOS lists for the app, so only one is ever on screen.
///
/// iOS ends a Live Activity after 8 hours but leaves it on the Lock Screen, frozen, for up to 4 more. Only
/// an active or stale one is live; starting a new one beside an ended one would show two cards, one of them
/// frozen. So a start first ends every listed card, an update ends every card but the one it updates, and
/// while the app is open a card over an hour old is replaced, so each opening starts the 8 hours again. iOS lets an
/// app start one only from the foreground, so in the background a card about to reach the end is ended by the app
/// instead, saying to open faBolus: iOS would leave its last glucose up. That card stays until the app can
/// replace it.
public enum LiveActivityPlan {
    /// One listed Live Activity.
    public struct Listed: Equatable, Sendable {
        public let id: String
        /// Active or stale: still updated by iOS. An ended card isn't, though it may still be on screen.
        public let isLive: Bool
        /// When this app started it, if it recorded that; ActivityKit doesn't say.
        public let startedAt: Date?

        public init(id: String, isLive: Bool, startedAt: Date?) {
            self.id = id
            self.isLive = isLive
            self.startedAt = startedAt
        }
    }

    public struct Decision: Equatable, Sendable {
        /// The one to update, if any.
        public var update: String?
        /// The ones to end and take off the screen now.
        public var end: [String]
        /// Whether to start a new one.
        public var start: Bool
        /// The one to end now but leave on the Lock Screen, saying to open faBolus.
        public var finish: String?

        public init(update: String?, end: [String], start: Bool, finish: String? = nil) {
            self.update = update
            self.end = end
            self.start = start
            self.finish = finish
        }
    }

    /// While the app is open, one older than this is replaced: iOS ends each 8 hours after it started, so one kept
    /// from the evening would end in the night.
    public static let replaceAfter: TimeInterval = 3600
    /// The same while a bolus or alert screen is up on the card: those are left alone until the end is near.
    public static let replaceBusyAfter: TimeInterval = 7 * 3600
    /// In the background, one older than this is ended by the app. A quarter of an hour before iOS would, as the
    /// app may be woken only every few minutes.
    public static let finishAfter: TimeInterval = 7.75 * 3600

    /// - Parameter busy: a bolus or alert screen is up on the card, or a bolus is going: its buttons are in use.
    public static func decide(_ listed: [Listed], appActive: Bool, busy: Bool = false, now: Date) -> Decision {
        let live = listed.filter(\.isLive)
        // The newest live one is kept, so a replacement just started isn't the one ended.
        let keep = live.max { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        let all = listed.map(\.id)
        guard let keep else {
            // Nothing live. An ended card is left up in the background, where nothing can replace it.
            return appActive
                ? Decision(update: nil, end: all, start: true) : Decision(update: nil, end: [], start: false)
        }
        let others = all.filter { $0 != keep.id }
        if let age = keep.startedAt.map(now.timeIntervalSince) {
            if appActive, age >= (busy ? replaceBusyAfter : replaceAfter) {
                return Decision(update: nil, end: all, start: true)
            }
            if !appActive, !busy, age >= finishAfter {
                return Decision(update: nil, end: others, start: false, finish: keep.id)
            }
        }
        return Decision(update: keep.id, end: others, start: false)
    }
}
