import RemoteProtocol

/// Whether the phone app is there: when to poll it, whether it is answering, and whether it hears this side.
///
/// The phone pushes a status on every change, so a poll is a backstop, and the way to say what this side holds.
/// Polls run often only while someone is looking: each one wakes the phone app.
public struct PhoneContact: Sendable, Hashable {
    /// The transport has a connection to the phone.
    public private(set) var connected = false
    public private(set) var lastHeard: ClientTime?
    private var pollSentAt: ClientTime?
    private var lastPollAt: ClientTime?
    public private(set) var misses = 0
    /// Asks the phone always answers (a bolus request, a poll for the chart) handed over since it last answered
    /// one, and when the first of them went.
    private var asks = 0
    private var askedSince: ClientTime?
    /// A message of another protocol version came, and no version 2 message since.
    public private(set) var mismatch: Mismatch?

    public enum Mismatch: Sendable, Hashable { case phoneTooOld, remoteTooOld }

    static let watchedPollSeconds = 15
    static let idlePollSeconds = 300
    static let maxPollSeconds = 120
    static let replySeconds = 12
    /// The phone counts as answering while it was heard from this recently.
    static let liveSeconds = 60
    static let oneWayAsks = 4
    static let oneWaySeconds = 45

    public init() {}

    /// Seconds between polls: often while the panel is open, slower after misses, rarely while it's closed.
    func pollInterval(watched: Bool) -> Int {
        guard watched else { return Self.idlePollSeconds }
        return min(Self.maxPollSeconds, Self.watchedPollSeconds << min(misses, 4))
    }

    /// A poll should go out now. One waiting for its answer too long is counted as missed first.
    mutating func pollDue(watched: Bool, now: ClientTime) -> Bool {
        guard connected else { return false }
        if let sent = pollSentAt {
            guard now.seconds(since: sent) >= Self.replySeconds else { return false }
            missed()
        }
        guard let last = lastPollAt else { return true }
        return now.seconds(since: last) >= pollInterval(watched: watched)
    }

    /// Asks for a poll at the next check, whatever the interval says.
    mutating func pollSoon() {
        lastPollAt = nil
        pollSentAt = nil
    }

    mutating func pollSent(now: ClientTime) {
        pollSentAt = now
        lastPollAt = now
    }

    mutating func missed() {
        pollSentAt = nil
        misses = min(misses + 1, 4)
    }

    mutating func connectionChanged(_ connected: Bool) {
        guard connected != self.connected else { return }
        self.connected = connected
        misses = 0
        // Nothing asked over the last connection is still on its way.
        answered()
        if connected { pollSoon() } else { pollSentAt = nil }
    }

    /// A version 2 message, just now. When it came is what counts, not when it says it was sent: the transport keeps
    /// no message for later, and the two devices' clocks needn't agree. Values in it age by their own times.
    /// - Parameter answers: it's a kind the phone sends to say where things stand, so it answers a poll.
    mutating func heard(answers: Bool, now: ClientTime) {
        mismatch = nil
        lastHeard = now
        guard answers else { return }
        pollSentAt = nil
        misses = 0
    }

    mutating func heardOtherVersion(_ mismatch: Mismatch) {
        self.mismatch = mismatch
        pollSentAt = nil
    }

    mutating func asked(now: ClientTime) {
        if asks == 0 { askedSince = now }
        asks += 1
    }

    mutating func answered() {
        asks = 0
        askedSince = nil
    }

    /// The asks add up, so the next poll asks for the chart too: its answer shows the link is back.
    var wantsProof: Bool { asks >= Self.oneWayAsks }

    /// The phone app has answered within the last minute. A Bluetooth connection alone doesn't say faBolus runs.
    public func isLive(now: ClientTime) -> Bool {
        guard connected, let lastHeard else { return false }
        return now.seconds(since: lastHeard) <= Self.liveSeconds
    }

    /// The phone's messages arrive but it answers none of ours: several asks it always answers went unanswered
    /// while it was heard from well after the first.
    public func isOneWay(now: ClientTime) -> Bool {
        guard asks >= Self.oneWayAsks, let askedSince, let lastHeard, isLive(now: now) else { return false }
        return lastHeard.uptime - askedSince.uptime >= Double(Self.oneWaySeconds)
    }
}
