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
    @ObservationIgnored private var toldLogin: Int?
    @ObservationIgnored private var lastLink: WatchLinkState?

    /// The Dexcom Share sign-in the watch may keep, or that it may keep none; `nil` before there ever was one. It goes live, at
    /// once or when the watch app is next open. Its end is also left for the app to find.
    @ObservationIgnored public var glucoseLogin: GlucoseLogin? {
        didSet {
            guard glucoseLogin != oldValue else { return }
            sendLogin()
            guard glucoseLogin?.account == nil, let lastLink else { return }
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
        case .kept, .login: break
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
        if !paired || !state.installed { toldLogin = nil }
        guard paired else { return }
        handler?(.deviceStatus(state.reachable ? .connected : .notConnected))
        // Reachable is the watch app open and ready for messages; there is nothing more to wait for.
        if state.reachable, !toldReachable { handler?(.characteristicsDiscovered) }
        toldReachable = state.reachable
        sendLogin()
    }

    private func sendLogin() {
        guard let login = glucoseLogin, login.revision != toldLogin, session.state.reachable else { return }
        // Before the answer, so that no second one goes meanwhile.
        toldLogin = login.revision
        session.send(login) { [weak self] answered in
            if !answered, self?.toldLogin == login.revision { self?.toldLogin = nil }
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
        let ended = glucoseLogin.flatMap { $0.account == nil ? $0.revision : nil }
        let messages = {
            KeptMessages(
                config: link.config.map { RemoteMessage.config($0).wire.json }, status: $0, loginEnded: ended)
        }
        let wire = { RemoteMessage.status(status).wire.json }
        if left.isDue(status, configRevision: link.config?.revision, now: date) { session.keep(messages(wire())) }
        if now.complicationShown,
            face.isDue(
                status.glucose, updatesLeft: now.complicationUpdatesLeft, secondsLeftToday: secondsLeftToday(date),
                now: date)
        {
            session.updateComplication(messages(wire()))
        }
    }

    private func secondsLeftToday(_ date: Date) -> TimeInterval {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
        return max(0, tomorrow.timeIntervalSince(date))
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

/// When the watch face is sent a reading. watchOS allows about 50 updates a day and there are 288 readings, so what is left
/// is spread over what is left of the day, and a few are held back for a glucose that enters another range.
struct ComplicationBudget {
    private var last: (reading: Timed<RemoteProtocol.GlucoseReading>, at: Date)?
    static let heldBack = 10
    static let shortest: TimeInterval = 5 * 60

    mutating func isDue(
        _ reading: Timed<RemoteProtocol.GlucoseReading>?, updatesLeft: Int, secondsLeftToday: TimeInterval, now: Date
    ) -> Bool {
        guard let reading, updatesLeft > 0 else { return false }
        if let last {
            guard reading.at != last.reading.at else { return false }
            let since = abs(now.timeIntervalSince(last.at))
            let sameRange =
                GlucoseRange.classify(reading.value.mgdl) == GlucoseRange.classify(last.reading.value.mgdl)
            let spare = max(0, updatesLeft - Self.heldBack)
            let spacing = spare > 0 ? max(Self.shortest, secondsLeftToday / Double(spare)) : .infinity
            guard since >= (sameRange ? spacing : Self.shortest) else { return false }
        }
        last = (reading, now)
        return true
    }
}
