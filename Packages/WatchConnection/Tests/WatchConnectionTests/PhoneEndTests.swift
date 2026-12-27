import Connectivity
import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import AppleWatchTransport
@testable import WatchLink

/// The phone's end by itself: what it tells the link, and what it leaves for a watch app that isn't open.
@MainActor
@Suite struct PhoneEndTests {
    @MainActor
    final class Session: ConnectivitySession {
        var state = ConnectivityState()
        var answers = true
        private(set) var sent: [Data] = []
        private(set) var logins: [DexcomAccess] = []
        private(set) var kept: [KeptMessages] = []
        private(set) var face: [KeptMessages] = []
        private var handler: (@MainActor (ConnectivityEvent) -> Void)?
        func start(_ handler: @escaping @MainActor (ConnectivityEvent) -> Void) { self.handler = handler }
        func send(_ message: Data, completion: @escaping @MainActor (Bool) -> Void) {
            sent.append(message)
            completion(answers)
        }
        func send(_ login: DexcomAccess, completion: @escaping @MainActor (Bool) -> Void) {
            logins.append(login)
            completion(answers)
        }
        func keep(_ messages: KeptMessages) { kept.append(messages) }
        func updateComplication(_ messages: KeptMessages) { face.append(messages) }
        func tell(_ event: ConnectivityEvent) { handler?(event) }
        func change(_ change: (inout ConnectivityState) -> Void) {
            change(&state)
            tell(.stateChanged)
        }
    }

    private static let watchThere: (inout ConnectivityState) -> Void = {
        $0.activated = true
        $0.paired = true
        $0.installed = true
    }

    private func started(_ session: Session) -> (AppleWatchTransport, () -> [String]) {
        let transport = AppleWatchTransport(session: session)
        let log = Log()
        log.transport = transport
        transport.start { log.lines.append(Self.name($0)) }
        return (transport, { log.lines })
    }

    /// Holds the transport too, as the link does: the session holds it weakly.
    @MainActor final class Log {
        var lines: [String] = []
        var transport: AppleWatchTransport?
    }

    private static func name(_ event: WatchTransportEvent) -> String {
        switch event {
        case .paired(let on): return on ? "paired" : "unpaired"
        case .deviceStatus(let status): return status.rawValue
        case .characteristicsDiscovered: return "ready"
        case .appStatus(let installed, _): return "installed \(installed == true)"
        case .sendProgress: return "progress"
        case .sendCompleted(let send, let result): return "\(send) \(result)"
        case .received: return "received"
        case .receivedUnreadable: return "unreadable"
        }
    }

    @Test func itSaysOnlyWhatChanged() {
        let session = Session()
        let (_, log) = started(session)
        #expect(log() == ["unpaired"])
        session.tell(.stateChanged)
        #expect(log() == ["unpaired"], "the link forgets what it holds each time it is told there's no watch")
        session.change(Self.watchThere)
        session.change { $0.reachable = true }
        #expect(log().suffix(4) == ["paired", "notConnected", "connected", "ready"])
        session.change { $0.reachable = false }
        session.change { $0.reachable = true }
        #expect(log().suffix(3) == ["notConnected", "connected", "ready"])
        // Another of the user's watches takes over.
        session.change { $0.activated = false }
        #expect(log().last == "unpaired")
    }

    @Test func aMessageThatCantGoLiveFailsAtOnce() {
        let session = Session()
        let (transport, log) = started(session)
        session.change(Self.watchThere)
        transport.transmit(.object(["a": .int(1)]), send: 7)
        #expect(session.sent.isEmpty && session.kept.isEmpty)
        #expect(log().contains { $0.hasPrefix("7 transientFailure") })
        session.change { $0.reachable = true }
        transport.transmit(.object(["a": .int(1)]), send: 8)
        #expect(session.sent.count == 1 && log().last == "8 delivered")
        session.answers = false
        transport.transmit(.object(["a": .int(1)]), send: 9)
        #expect(log().contains { $0.hasPrefix("9 transientFailure") })
        transport.transmit(.string(String(repeating: "x", count: 70_000)), send: 10)
        #expect(log().last?.hasPrefix("10 undeliverable") == true && session.sent.count == 2)
    }

    @Test func aMessageThatIsntOneIsSaidToBe() {
        let session = Session()
        let (_, log) = started(session)
        session.tell(.received(Data("{".utf8)))
        #expect(log().last == "unreadable")
    }

    // MARK: What is left for later

    private func status(_ mgdl: Int, at: Int, iob: Int = 0) -> StatusPayload {
        StatusPayload(
            sentAt: at, configRevision: "r", pumpLink: .connected,
            glucose: Timed(RemoteProtocol.GlucoseReading(mgdl: mgdl, trend: .flat, backup: false), at: at),
            insulinOnBoardMilliunits: Timed(iob, at: at), bolusBlock: nil)
    }

    private func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + seconds)) }
    /// 2027-01-16 00:00 UTC, and that many seconds.
    private func midnight(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(1_800_057_600 + seconds)) }
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    @Test func aNewReadingIsLeftAtOnceAndTheRestOnceAMinute() {
        var left = LeftForWatch()
        let first = status(100, at: 0)
        expect(left.isDue(first, configRevision: "r", now: date(0)))
        var later = first
        later.sentAt = 5
        expect(!left.isDue(later, configRevision: "r", now: date(5)), "only its time changed")
        later.insulinOnBoardMilliunits = Timed(50, at: 6)
        expect(!left.isDue(later, configRevision: "r", now: date(6)))
        expect(left.isDue(later, configRevision: "r", now: date(61)))
        expect(left.isDue(status(105, at: 62), configRevision: "r", now: date(62)))
        expect(!left.isDue(status(105, at: 62), configRevision: "s", now: date(63)))
        expect(left.isDue(status(105, at: 62), configRevision: "s", now: date(130)), "the settings changed")
    }

    /// A whole day of readings every five minutes: the updates last to the end of it, a new range is shown at once, and
    /// none is spent twice on one reading.
    @Test(arguments: [nil, NightHours(start: 23 * 60, end: 7 * 60)]) func theWatchFacesUpdatesLastTheDay(
        night: NightHours?
    ) {
        var budget = ComplicationBudget()
        var left = 50
        var sentAt: [Int] = []
        let day = 86_400
        for at in stride(from: 0, to: day, by: 300) {
            // In range but for an hour's low in the evening.
            let mgdl = (72_000..<75_600).contains(at) ? 60 : 120
            let reading = Timed(RemoteProtocol.GlucoseReading(mgdl: mgdl, trend: .flat, backup: false), at: at)
            for _ in 0..<2
            where budget.isDue(reading, updatesLeft: left, night: night, calendar: utc, now: midnight(at)) {
                left -= 1
                sentAt.append(at)
            }
        }
        #expect(sentAt.count <= 50 && Set(sentAt).count == sentAt.count)
        #expect(sentAt.contains(72_000) && sentAt.contains(75_600), "into the low and out of it")
        let gaps = zip(sentAt, sentAt.dropFirst()).map { $1 - $0 }
        guard night != nil else {
            #expect((gaps.max() ?? 0) <= 3600 && day - (sentAt.last ?? 0) <= 3600)
            return
        }
        // Closer together by day than with no night to save for, and few through it.
        let byDay = sentAt.filter { (7 * 3600..<23 * 3600).contains($0) }
        #expect(byDay.count >= 34 && sentAt.count - byDay.count <= 8, "\(byDay.count) of \(sentAt.count)")
        #expect(day - (sentAt.last ?? 0) <= 2 * 3600)
    }

    /// 20 mg/dL away from what the face shows doesn't wait its turn, in range or not; a slow drift does.
    @Test func aBigChangeIsShownAtOnce() {
        var budget = ComplicationBudget()
        func due(_ mgdl: Int, _ at: Int) -> Bool {
            let reading = Timed(RemoteProtocol.GlucoseReading(mgdl: mgdl, trend: .flat, backup: false), at: at)
            return budget.isDue(reading, updatesLeft: 30, night: nil, calendar: utc, now: midnight(at))
        }
        expect(due(100, 0))
        expect(!due(110, 300))
        expect(!due(119, 600))
        expect(due(120, 900))
        expect(!due(101, 1200))
        expect(due(100, 1500))
    }

    /// No updates to spare: the few held back still go to what can't wait.
    @Test func theLastUpdatesAreForWhatCantWait() {
        var budget = ComplicationBudget()
        func due(_ mgdl: Int, _ at: Int) -> Bool {
            let reading = Timed(RemoteProtocol.GlucoseReading(mgdl: mgdl, trend: .flat, backup: false), at: at)
            return budget.isDue(reading, updatesLeft: 10, night: nil, calendar: utc, now: midnight(at))
        }
        expect(due(100, 0))
        expect(!due(105, 80_000))
        expect(due(65, 80_300))
    }

    @Test func theNightMayRunPastMidnight() {
        let night = NightHours(start: 22 * 60, end: 6 * 60)
        #expect(
            night.contains(0) && night.contains(23 * 3600) && !night.contains(6 * 3600) && !night.contains(12 * 3600))
        #expect(night.seconds(from: 0) == 8 * 3600 && night.seconds(from: 12 * 3600) == 2 * 3600)
        #expect(NightHours(start: 60, end: 60).seconds(from: 0) == 0, "no night at all")
        #expect(NightHours(start: 60, end: 120).seconds(from: 90 * 60) == 1800)
    }

    // MARK: The log

    /// Every update for the watch face is in the diagnostics with the age of its reading, and never a glucose value.
    @Test func whatIsSentIsLogged() throws {
        let session = Session()
        let transport = AppleWatchTransport(session: session, clock: { [self] in midnight(4000) }, calendar: utc)
        transport.recentReadings = { [.init(at: 1_800_057_600, mgdl: 137)] }
        transport.start { _ in }
        session.change {
            Self.watchThere(&$0)
            $0.complicationShown = true
            $0.complicationUpdatesLeft = 31
        }
        var link = WatchLinkState()
        link.status = status(142, at: 1_800_057_600 + 3700)
        transport.linkChanged(link)
        session.change { $0.reachable = true }
        transport.transmit(.object([:]), send: 1)
        session.answers = false
        transport.transmit(.object([:]), send: 2)
        let lines = transport.diagnostics
        #expect(lines.contains { $0.hasSuffix("reading 300 s old, 30 left") }, "\(lines)")
        #expect(lines.contains("Live messages since faBolus started: 2, not answered: 1"))
        #expect(lines.contains { $0.hasSuffix(" opened") })
        #expect(!lines.contains { $0.contains("142") || $0.contains("137") })
        // The chart's readings went with it.
        let face = try #require(session.face.first?.history)
        guard case .message(.history(let history)) = RemoteMessage.receive(try WireValue(json: face)) else {
            Issue.record("no history")
            return
        }
        #expect(history.points.map(\.mgdl) == [137])
    }

    @Test func withNoUpdatesLeftNoneIsAskedFor() {
        var budget = ComplicationBudget()
        let reading = Timed(RemoteProtocol.GlucoseReading(mgdl: 50, trend: .flat, backup: false), at: 0)
        expect(!budget.isDue(reading, updatesLeft: 0, night: nil, calendar: utc, now: date(0)))
        expect(!budget.isDue(nil, updatesLeft: 5, night: nil, calendar: utc, now: date(0)))
    }
}
