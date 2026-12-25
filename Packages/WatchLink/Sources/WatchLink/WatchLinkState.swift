import Foundation
import RemoteProtocol

/// One thing waiting to go to the watch. Status, config and history each hold one slot whose content is
/// always the newest, so a status sent in reply to a poll and one pushed on a change are the same message
/// and coalescing them loses nothing. Outcomes, dismiss results and unknown-outcome answers are kept per
/// request.
public enum OutboxItem: Sendable, Hashable {
    case outcome(requestId: String)
    case dismissResult(requestId: String)
    /// A review of the unknown outcomes, or the answer to clearing them, for one request.
    case unknownOutcomeAnswer(requestId: String)
    case legacyReply(Int)
    case incompatible
    case config
    case status
    case history

    /// What it is, with no request ID, for the diagnostics export.
    var kind: String {
        switch self {
        case .outcome: "bolus outcome"
        case .dismissResult: "dismiss result"
        case .unknownOutcomeAnswer: "unknown outcome answer"
        case .legacyReply: "version 1 reply"
        case .incompatible: "incompatible"
        case .config: "config"
        case .status: "status"
        case .history: "history"
        }
    }

    /// An answer to one of the watch's requests, a bolus outcome above all.
    var isResult: Bool {
        switch self {
        case .outcome, .dismissResult, .unknownOutcomeAnswer: true
        case .legacyReply, .incompatible, .config, .status, .history: false
        }
    }
}

extension StatusPayload {
    /// Nothing here is news to the watch but newer readings of the pump: the same alerts, bolus, block, settings and
    /// pump state. A reading that came or went is news, and so is a new glucose: it's what the watch is for, and iOS may
    /// suspend the app before a wait ends.
    func differsOnlyByReadings(from last: StatusPayload) -> Bool {
        // The phone places one reading seconds apart each time it reads the pump's clock.
        func same(_ a: Timed<GlucoseReading>?, _ b: Timed<GlucoseReading>?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return a.value == b.value && abs(a.at - b.at) < 30
        }
        guard same(glucose, last.glucose) else { return false }
        func bare(_ s: StatusPayload) -> StatusPayload {
            var s = s
            s.sentAt = 0
            (s.glucose, s.insulinOnBoardMilliunits, s.reservoirMilliunits, s.battery) = (nil, nil, nil, nil)
            s.basal?.at = 0
            s.calculator?.at = 0
            s.controlIQ?.at = 0
            s.maxBasalMilliunitsPerHour?.at = 0
            return s
        }
        func has(_ s: StatusPayload) -> [Bool] {
            [s.insulinOnBoardMilliunits != nil, s.reservoirMilliunits != nil, s.battery != nil]
        }
        return has(self) == has(last) && bare(self) == bare(last)
    }
}

/// The link's whole state. `WatchLinkReducer` is the only thing that changes it.
public struct WatchLinkState: Sendable {
    public struct InFlight: Sendable, Hashable {
        public var send: Int
        public var item: OutboxItem
        /// The content version that went out; a newer one set meanwhile is still due afterwards.
        public var version: Int
        public var startedAt: LinkSeconds
        public var lastProgressAt: LinkSeconds
        /// The new alerts a status is for.
        var alerts = NewAlerts()
        /// It went past a backoff or a hold for a new alert.
        var pastWait = false
        /// The revision a config carries.
        var configRevision: String?
    }

    /// A send the watchdog gave up on, kept for its late completion.
    public struct Stalled: Sendable, Hashable {
        public var send: Int
        public var item: OutboxItem
        public var version: Int
        /// Until when it may still be with the SDK.
        public var holdUntil: LinkSeconds
        var alerts = NewAlerts()
        var pastWait = false
        var configRevision: String?
    }

    /// The new alerts one status goes for. One that leaves the list later is taken out, so a late answer says
    /// nothing about the same alert raised again.
    struct NewAlerts: Sendable, Hashable {
        /// Those it lists.
        var brings: Set<String> = []
        /// Those it leaves out, for the watch to see them gone before they come back (`leftAtSend`).
        var omits: Set<String> = []

        var all: Set<String> { brings.union(omits) }

        mutating func keep(_ listed: Set<String>) {
            brings.formIntersection(listed)
            omits.formIntersection(listed)
        }
    }

    struct Pending: Sendable {
        var message: RemoteMessage?
        var legacy: WireValue?
        var version: Int
        var attempts = 0
        /// This result already went past a wait once, ahead of a new alert.
        var wentPastWait = false
        /// A status with nothing new but readings, which waits its turn (`routineStatusSpacing`).
        var isRoutine = false
        /// A status the watch asked for, which never becomes routine.
        var isAnswer = false
    }

    public private(set) var phase: WatchLinkPhase = .notPaired

    public internal(set) var paired = false
    public internal(set) var device: WatchDeviceStatus = .unknown
    /// The transport finished setting up, a probe found the app, or a message arrived: the watch can
    /// take messages while it stays connected.
    public internal(set) var shownReady = false
    /// `false` once the watch says the app isn't installed; `nil` when unknown.
    public internal(set) var appInstalled: Bool?
    /// The last message from the watch was version 1: it runs the old app, which can't read the config,
    /// status or history, so only the replies to its messages go to it until a version 2 message arrives.
    public internal(set) var peerIsLegacy = false
    /// The watch app said in its last poll that it handles a pump with no screen of its own (`noScreenPump`).
    public internal(set) var peerHandlesNoScreenPump = false

    public internal(set) var config: WatchConfig?
    public internal(set) var status: StatusPayload?
    public internal(set) var history: HistoryPayload?

    var due: [OutboxItem: Pending] = [:]
    /// Outcomes and dismiss results in the order they were first queued, so one request's outcome isn't
    /// sent before an earlier one's.
    var resultOrder: [OutboxItem] = []
    var legacyOrder: [Int] = []
    var nextLegacy = 0
    var contentVersion = 0

    public internal(set) var inFlight: InFlight?
    var nextSend = 1
    public internal(set) var backoffUntil: LinkSeconds?
    var backoffLevel = 0
    var stallStreak = 0
    var lastReregisterAt: LinkSeconds?
    /// Sends given up on whose completion hasn't come, oldest first.
    public internal(set) var stalled: [Stalled] = []
    /// The next send waits until then, for the newest stalled one's completion.
    public internal(set) var stalledHoldUntil: LinkSeconds?
    /// A status that went past a wait for a new alert stalled or failed. Until then everything but a result waits for
    /// it: a bolus outcome never waits longer because an alert went ahead.
    public internal(set) var alertHoldUntil: LinkSeconds?
    /// When the first send of an unbroken run without any completion went out; `nil` once one completes.
    var silentSince: LinkSeconds?
    /// Sends in that run that got no completion although the watch was heard from around the time they went, each
    /// with a message of its own.
    var silentWhileHeard = 0
    /// When the message that counted the last of them arrived.
    var silentHeardAt: LinkSeconds?

    /// The alerts the current status asks the watch to announce that a delivered status has carried.
    var deliveredAlerts: Set<String> = []
    /// Statuses handed to the transport with each alert not yet delivered.
    var alertTries: [String: Int] = [:]
    /// Alerts the watch may hold that have left the list since, with the first send that could show it so. The
    /// watch announces an alert once until it sees it leave, so one that comes back before a status from then on
    /// is delivered is left out of the next status, and goes in the one after it.
    var leftAtSend: [String: Int] = [:]
    /// When the phone raised each alert showing, for the timing log.
    var alertsRaisedAt: [String: LinkSeconds] = [:]

    /// When the watch last became able to take messages.
    var readySince: LinkSeconds = 0
    /// When the chart waiting now was first wanted.
    var historyWantedAt: LinkSeconds?
    /// The status last handed to the transport, and when.
    var sentStatus: StatusPayload?
    var statusSentAt: LinkSeconds?
    /// The watch asked for fresh values, as its bolus screen does when it opens: until then no status waits.
    var freshUntil: LinkSeconds?
    /// The revision of the config the watch holds: the last one delivered, or the one its poll named.
    var heldConfigRevision: String?

    var probe = 0
    var probeOutstanding = false
    /// When the next probe goes out, or the outstanding one is given up on. `nil`: as soon as one is wanted.
    var nextProbeAt: LinkSeconds?
    /// A reconnect or a return to the foreground asked for a probe, even of a watch shown not to have the
    /// app.
    var probeRequested = false
    var probesWithoutAnswer = 0

    public internal(set) var telemetry = WatchLinkTelemetry()

    public init() {}

    /// The watch can take a message now.
    public var isReady: Bool { paired && device == .connected && shownReady && appInstalled != false }

    /// The transport takes sends and never completes them, while the watch's own messages arrive: Garmin's iOS
    /// SDK can get here when Bluetooth drops during a send, and only a new app process is known to clear it
    /// (docs/ASSUMPTIONS.md, 89). A watch out of reach isn't this: it isn't heard from. Any completion,
    /// however late or whatever it says, ends it.
    public var sendsStuck: Bool { silentWhileHeard >= Self.stuckAfter }
    static let stuckAfter = 3

    /// The alerts the current status asks the watch to announce that it hasn't been given. The phone's intent
    /// decides: a quiet one is only listed, so it travels as any status does.
    var newAlerts: Set<String> {
        guard !peerIsLegacy, let status else { return [] }
        return Self.toAnnounce(status).subtracting(deliveredAlerts)
    }

    static func toAnnounce(_ status: StatusPayload) -> Set<String> {
        Set(status.alerts.filter { $0.intent == .alert }.map(\.id))
    }

    /// New alerts still on their way ahead of routine traffic, by wire ID; one tried `maxAlertAttempts` times
    /// goes as any status does. While the watch is connected the app asks iOS for background time for these,
    /// or the link's timers stop with the app and a retry waits for whatever wakes it next.
    public func alertsOnTheirWay(_ configuration: WatchLinkConfiguration = .init()) -> Set<String> {
        guard due[.status] != nil else { return [] }
        return newAlerts.filter { alertTries[$0, default: 0] < configuration.maxAlertAttempts }
    }

    /// What is waiting to be sent, for diagnostics.
    public var queued: [OutboxItem] { WatchLinkReducer.order(self, configuration: .init()) }

    mutating func derivePhase(now: LinkSeconds, reason: String, limit: Int) {
        let next: WatchLinkPhase
        if !paired {
            next = .notPaired
        } else if appInstalled == false {
            next = .appNotInstalled
        } else if !isReady {
            next = .unreachable
        } else if inFlight != nil {
            next = .awaitingReply
        } else if backoffUntil != nil || stalledHoldUntil != nil || alertHoldUntil != nil {
            next = .backingOff
        } else {
            next = .reachable
        }
        guard next != phase else { return }
        telemetry.transitions.append(.init(at: now, from: phase, to: next, reason: reason))
        if telemetry.transitions.count > limit {
            telemetry.transitions.removeFirst(telemetry.transitions.count - limit)
        }
        phase = next
    }
}
