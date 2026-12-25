import RemoteClient
import RemoteProtocol

/// One alert on a screen of its own: come up by itself over what was showing, or opened from the list. What it offers
/// follows the phone's latest status, never the card's copy, so an alert that went offers nothing.
public struct AlertCard: Sendable, Equatable, Identifiable {
    public let alert: AlertItem
    /// Opened from the Alerts screen, which shows what becomes of a clear.
    public let fromList: Bool
    /// What it came up over: a bolus being entered or its request, which it must never keep the user from.
    let overBolus: Bool
    let shownAt: Double
    var touchedAt: Double?

    public var id: String { alert.id }

    /// A card can come up under a tap meant for the screen beneath it, so at first it takes none.
    static let settleSeconds = 1.0

    /// What a card can do now.
    public struct Offer: Sendable, Equatable {
        /// The phone no longer lists it: it says "Cleared" and closes itself.
        public var isGone = false
        public var clear = false
        public var bolus = false
        /// "Clear" for one that repeats on the phone until acknowledged and can't be cleared from here.
        public var acknowledge = false
        /// Closing it dismisses it on the phone too.
        public var dismisses = false
        /// Only its button closes it: it repeats on the phone until acknowledged, and no bolus is waiting under it.
        public var mustAnswer = false
    }

    /// - Parameters:
    ///   - items: the alerts as they stand.
    ///   - known: a status has come: before one there's nothing to judge by.
    ///   - bolusGoing: a bolus can be cancelled, whose Cancel no card may stand in front of.
    public func offer(_ items: [AlertItem], known: Bool, bolusGoing: Bool) -> Offer {
        guard let now = items.first(where: { $0.id == alert.id }) else { return Offer(isGone: known) }
        var offer = Offer()
        let actions = now.actions
        offer.bolus = actions.contains(.bolus)
        offer.dismisses = actions.contains(.dismiss)
        offer.clear = now.dismissable && !offer.bolus && !offer.dismisses
        let repeats = actions.contains(.acknowledge)
        offer.acknowledge = repeats && !offer.clear
        offer.mustAnswer = repeats && !bolusGoing && !overBolus
        return offer
    }

    func takesTap(_ now: ClientTime) -> Bool { now.uptime - shownAt >= Self.settleSeconds }

    /// Gone, and left alone long enough that closing it takes no tap meant for it.
    func closesItself(_ offer: Offer, _ now: ClientTime) -> Bool {
        offer.isGone && now.uptime - max(shownAt, touchedAt ?? 0) >= Self.settleSeconds
    }
}
