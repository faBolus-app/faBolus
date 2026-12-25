import RemoteProtocol

/// The phone's latest status and when it arrived.
///
/// A value's age is the older of two estimates, so neither clock can make it look newer than it is: the phone's
/// own view when it sent the status (`sentAt - at`) plus the time since it arrived, whatever the difference
/// between the clocks; and this clock less `at`, however long the message was held on its way.
public struct ReceivedStatus: Sendable, Hashable {
    public private(set) var payload: StatusPayload
    public private(set) var receivedAt: ClientTime
    /// This clock less the phone's, as each recent status showed it, its time in transit included.
    private var offsets: [Int]
    /// This clock less its uptime when the last status arrived: another value means it was set since.
    private var clockBase: Double
    /// It was left by the phone earlier rather than sent just now, so it says nothing about the phone's clock.
    public private(set) var isKept = false

    static let maxOffsets = 8
    /// How far behind this clock a message's `sentAt` may be and still count as sent just now: transit, and the
    /// clocks' small disagreement.
    static let clockAllowance = 30
    /// The clocks moving against each other by more than this is one of them being set, not transit.
    static let clockStep = 5

    public init(_ payload: StatusPayload, at now: ClientTime) {
        self.payload = payload
        receivedAt = now
        offsets = [now.wall - payload.sentAt]
        clockBase = Double(now.wall) - now.uptime
    }

    /// One the phone left for later. The clocks are taken to agree until a live one shows how they differ.
    init(kept payload: StatusPayload, at now: ClientTime) {
        self.init(payload, at: now)
        offsets = []
        isKept = true
    }

    /// Takes a newer one the phone left for later. What is known of the clocks stays.
    mutating func acceptKept(_ next: StatusPayload, at now: ClientTime) -> Bool {
        guard next.sentAt > payload.sentAt else { return false }
        payload = next
        receivedAt = now
        isKept = true
        return true
    }

    /// Takes a newer status. False, changing nothing, for one sent before the one held (late or reordered),
    /// unless the one held was dated well ahead of this clock: the phone's clock was fast and has been set right.
    mutating func accept(_ next: StatusPayload, at now: ClientTime) -> Bool {
        if next.sentAt < payload.sentAt,
            now.wall - next.sentAt > Self.clockAllowance || payload.sentAt - now.wall <= Self.clockAllowance
        {
            return false
        }
        payload = next
        receivedAt = now
        isKept = false
        let base = Double(now.wall) - now.uptime
        let offset = now.wall - next.sentAt
        // This clock was set, or the phone's was set back or this one's ran ahead of it: what the earlier statuses
        // showed is about clocks that no longer are. Kept, it would date a request in the phone's future.
        if abs(base - clockBase) > Double(Self.clockStep) || offset > (offsets.min() ?? offset) + Self.clockAllowance {
            offsets = []
        }
        clockBase = base
        offsets.append(offset)
        if offsets.count > Self.maxOffsets { offsets.removeFirst() }
        return true
    }

    /// Seconds from `at` (a time by the phone's clock) to now. Never negative.
    public func age(of at: Int, now: ClientTime) -> Int {
        max(max(0, payload.sentAt - at) + now.seconds(since: receivedAt), now.wall - at)
    }

    public func age<V>(_ value: Timed<V>, now: ClientTime) -> Int { age(of: value.at, now: now) }

    /// The phone's clock now, as near as this side can tell. Transit only adds to a difference between the
    /// clocks, so the smallest recent one is the closest, and the estimate is never ahead of the phone's. A bolus
    /// request is stamped with it, because the phone judges the request's age on its own clock.
    public func phoneNow(_ now: ClientTime) -> Int { now.wall - (offsets.min() ?? 0) }

}
