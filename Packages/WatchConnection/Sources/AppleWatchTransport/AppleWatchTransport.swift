import Connectivity
import Foundation
import Observation
import RemoteProtocol
import WatchLink
import faBolusCore

/// The phone's end of the link to the Apple Watch: a transport under the phone's `WatchLink`, which decides what is sent
/// and when. While the watch app is open messages go live, each answered by it. While it isn't, the link has nothing to
/// send to, and this leaves the latest status for the app and its complications to find.
@Observable @MainActor
public final class AppleWatchTransport: WatchTransport {
    /// What Settings says about the watch.
    public private(set) var state = ConnectivityState()

    @ObservationIgnored private let session: any ConnectivitySession
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: Calendar
    /// Keeps the app running a moment longer: a message from the watch woke it, and what it asks for has only begun.
    @ObservationIgnored private let stayAwake: () -> Void
    @ObservationIgnored private var handler: (@MainActor (WatchTransportEvent) -> Void)?
    @ObservationIgnored private var toldPaired: Bool?
    @ObservationIgnored private var toldReachable = false
    @ObservationIgnored private var left = LeftForWatch()
    @ObservationIgnored private var face = ComplicationBudget()
    @ObservationIgnored private var sendLog = WatchSendLog()
    /// The last hours of glucose, oldest first, left with a status for the watch face's chart.
    @ObservationIgnored public var recentReadings: () -> [HistoryPayload.Point] = { [] }
    /// When the user usually sleeps: the watch face then gets fewer of the day's updates.
    @ObservationIgnored public var night: () -> NightHours? = { nil }
    @ObservationIgnored private var toldAccess: Int?
    @ObservationIgnored private var lastLink: WatchLinkState?

    /// What the watch may read of Dexcom's by itself; `nil` before that was ever set. It goes live, at once or when the watch
    /// app is next open. All but the account in it is also left for the app to find.
    @ObservationIgnored public var dexcomAccess: DexcomAccess? {
        didSet {
            guard dexcomAccess != oldValue else { return }
            sendAccess()
            guard let lastLink else { return }
            left = LeftForWatch()
            linkChanged(lastLink)
        }
    }

    /// WatchConnectivity refuses a live message over 65,536 bytes; this leaves room for its own wrapping.
    static let maxMessageBytes = 60_000

    public init(
        session: any ConnectivitySession, clock: @escaping () -> Date = Date.init, calendar: Calendar = .current,
        stayAwake: @escaping () -> Void = {}
    ) {
        self.session = session
        self.clock = clock
        self.calendar = calendar
        self.stayAwake = stayAwake
    }

    public func start(_ handler: @escaping @MainActor (WatchTransportEvent) -> Void) {
        self.handler = handler
        report()
        session.start { [weak self] in self?.take($0) }
    }

    private func take(_ event: ConnectivityEvent) {
        switch event {
        case .stateChanged: report()
        case .received(let data):
            stayAwake()
            handler?((try? WireValue(json: data)).map(WatchTransportEvent.received) ?? .receivedUnreadable)
        // The phone leaves things for the watch, never the other way round.
        case .kept, .dexcomAccess: break
        }
    }

    private func report() {
        state = session.state
        let paired = state.activated && state.paired
        // Only a change: told again that there's no watch, the link would forget what the host has given it.
        if paired != toldPaired {
            toldPaired = paired
            toldReachable = false
            handler?(.paired(paired))
        }
        // Another watch, or the app put on this one again, holds none.
        if !paired || !state.installed { toldAccess = nil }
        if state.reachable != toldReachable { sendLog.add(state.reachable ? .opened : .closed, at: clock()) }
        guard paired else { return }
        handler?(.deviceStatus(state.reachable ? .connected : .notConnected))
        // Reachable is the watch app open and ready for messages; there is nothing more to wait for.
        if state.reachable, !toldReachable { handler?(.characteristicsDiscovered) }
        toldReachable = state.reachable
        sendAccess()
    }

    private func sendAccess() {
        guard let access = dexcomAccess, access.revision != toldAccess, session.state.reachable else { return }
        // Before the answer, so that no second one goes meanwhile.
        toldAccess = access.revision
        session.send(access) { [weak self] answered in
            if !answered, self?.toldAccess == access.revision { self?.toldAccess = nil }
        }
    }

    public func transmit(_ message: WireValue, send: Int) {
        let data = message.json
        guard data.count <= Self.maxMessageBytes else {
            handler?(.sendCompleted(send: send, .undeliverable("too large")))
            return
        }
        guard session.state.reachable else {
            handler?(.sendCompleted(send: send, .transientFailure("the watch app isn't open")))
            report()
            return
        }
        session.send(data) { [weak self] answered in
            self?.sendLog.sentLive(answered: answered)
            self?.handler?(.sendCompleted(send: send, answered ? .delivered : .transientFailure("no answer")))
            // A message from the watch counts it as connected; if it has closed since, the link should know.
            if !answered { self?.report() }
        }
    }

    public func probeAppStatus(probe: Int) {
        handler?(.appStatus(installed: session.state.installed, probe: probe))
    }

    /// Nothing to rebuild: the session is the system's.
    public func reregister() {}

    public func linkChanged(_ link: WatchLinkState) {
        lastLink = link
        guard let status = link.status else { return }
        let now = session.state
        // Open, it gets everything live and saves it itself.
        guard now.activated, now.paired, now.installed, !now.reachable else { return }
        let date = clock()
        let ended = dexcomAccess.flatMap { $0.account == nil ? $0.revision : nil }
        let messages = {
            KeptMessages(
                config: link.config.map { RemoteMessage.config($0).wire.json }, status: $0,
                history: self.historyLeft(date), accountEnded: ended,
                readsSensor: self.dexcomAccess?.readsSensor == true, accessRevision: self.dexcomAccess?.revision)
        }
        let wire = { RemoteMessage.status(status).wire.json }
        if left.isDue(status, configRevision: link.config?.revision, now: date) {
            session.keep(messages(wire()))
            sendLog.add(.left(reading: status.glucose?.at), at: date)
        }
        if now.complicationShown,
            face.isDue(
                status.glucose, updatesLeft: now.complicationUpdatesLeft, night: night(), calendar: calendar, now: date)
        {
            session.updateComplication(messages(wire()))
            sendLog.add(.face(reading: status.glucose?.at, updatesLeft: now.complicationUpdatesLeft - 1), at: date)
        }
    }

    private func historyLeft(_ date: Date) -> Data? {
        let points = recentReadings()
        guard !points.isEmpty else { return nil }
        let sentAt = Int(date.timeIntervalSince1970)
        return RemoteMessage.history(.newest(points, sentAt: sentAt)).wire.json
    }

    public var diagnostics: [String] {
        let now = session.state
        return [
            "Paired: \(now.paired), app installed: \(now.installed), open: \(now.reachable)",
            "faBolus on the watch face: \(now.complicationShown), updates left today: \(now.complicationUpdatesLeft)"
        ] + sendLog.lines(now: clock())
    }
}

/// When the status is left again for a watch app that isn't open: with a new reading at once, and with any other change
/// at most once a minute, as the pump is read far more often than anyone opens the watch app.
struct LeftForWatch {
    private var last: (status: StatusPayload, revision: String?, at: Date)?
    static let spacing: TimeInterval = 60

    mutating func isDue(_ status: StatusPayload, configRevision: String?, now: Date) -> Bool {
        if let last {
            var same = status
            // When it was built says nothing new.
            same.sentAt = last.status.sentAt
            guard same != last.status || configRevision != last.revision else { return false }
            let newReading = status.glucose?.at != last.status.glucose?.at
            // A clock set back would otherwise hold this for as long as it was set back.
            guard newReading || abs(now.timeIntervalSince(last.at)) >= Self.spacing else { return false }
        }
        last = (status, configRevision, now)
        return true
    }
}

/// When the user usually sleeps, in minutes after midnight. It may run past midnight.
public struct NightHours: Sendable, Hashable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    /// Its parts within one day, midnight to midnight.
    private var parts: [Range<Double>] {
        let (start, end) = (Double(start * 60), Double(end * 60))
        guard start != end else { return [] }
        return start < end ? [start..<end] : [0..<end, start..<86_400]
    }

    func contains(_ second: Double) -> Bool { parts.contains { $0.contains(second) } }

    /// Seconds of it from `second` of the day to the end of the day.
    func seconds(from second: Double) -> Double {
        parts.reduce(0) { $0 + max(0, $1.upperBound - max($1.lowerBound, second)) }
    }
}

/// When the watch face is sent a reading. watchOS allows about 50 updates a day and there are 288 readings, so what is left
/// is spread over what is left of the day, more thinly over the night, when few look. A few are held back for what can't
/// wait: glucose that enters another range, or that has moved far from what the face shows.
struct ComplicationBudget {
    private var last: (reading: Timed<RemoteProtocol.GlucoseReading>, at: Date)?
    static let heldBack = 10
    static let shortest: TimeInterval = 5 * 60
    /// As Loop judges it: a change someone would act on.
    static let farMgdl = 20
    /// An hour of the night counts as this much of a waking one.
    static let nightShare = 0.25

    mutating func isDue(
        _ reading: Timed<RemoteProtocol.GlucoseReading>?, updatesLeft: Int, night: NightHours?, calendar: Calendar,
        now: Date
    ) -> Bool {
        guard let reading, updatesLeft > 0 else { return false }
        if let last {
            guard reading.at != last.reading.at else { return false }
            let (shown, next) = (last.reading.value.mgdl, reading.value.mgdl)
            let canWait =
                GlucoseRange.classify(next) == GlucoseRange.classify(shown) && abs(next - shown) < Self.farMgdl
            let spacing = Self.spacing(updatesLeft: updatesLeft, night: night, calendar: calendar, now: now)
            guard abs(now.timeIntervalSince(last.at)) >= (canWait ? spacing : Self.shortest) else { return false }
        }
        last = (reading, now)
        return true
    }

    static func spacing(updatesLeft: Int, night: NightHours?, calendar: Calendar, now: Date) -> TimeInterval {
        let spare = max(0, updatesLeft - heldBack)
        guard spare > 0 else { return .infinity }
        let second = min(86_400, max(0, now.timeIntervalSince(calendar.startOfDay(for: now))))
        let asleep = night?.seconds(from: second) ?? 0
        let left = 86_400 - second - asleep * (1 - nightShare)
        let share = night?.contains(second) == true ? nightShare : 1
        return max(shortest, left / Double(spare) / share)
    }
}
