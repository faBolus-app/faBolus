import Connectivity
import Foundation
import RemoteProtocol
import Testing
import WatchLink
import faBolusCore

@testable import AppleWatchTransport

/// The phone's end by itself: what it tells the link, and what it leaves for a watch app that isn't open.
@MainActor
@Suite struct PhoneEndTests {
    @MainActor
    final class Session: ConnectivitySession {
        var state = ConnectivityState()
        var answers = true
        private(set) var sent: [Data] = []
        private(set) var logins: [GlucoseLogin] = []
        private(set) var kept: [KeptMessages] = []
        private(set) var face: [KeptMessages] = []
        private var handler: (@MainActor (ConnectivityEvent) -> Void)?
        func start(_ handler: @escaping @MainActor (ConnectivityEvent) -> Void) { self.handler = handler }
        func send(_ message: Data, completion: @escaping @MainActor (Bool) -> Void) {
            sent.append(message)
            completion(answers)
        }
        func send(_ login: GlucoseLogin, completion: @escaping @MainActor (Bool) -> Void) {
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
    @Test func theWatchFacesUpdatesLastTheDay() {
        var budget = ComplicationBudget()
        var left = 50
        var sentAt: [Int] = []
        let day = 86_400
        for at in stride(from: 0, to: day, by: 300) {
            // In range but for an hour's low in the evening.
            let mgdl = (72_000..<75_600).contains(at) ? 60 : 120
            let reading = Timed(RemoteProtocol.GlucoseReading(mgdl: mgdl, trend: .flat, backup: false), at: at)
            for _ in 0..<2
            where budget.isDue(reading, updatesLeft: left, secondsLeftToday: Double(day - at), now: date(at)) {
                left -= 1
                sentAt.append(at)
            }
        }
        #expect(sentAt.count <= 50 && Set(sentAt).count == sentAt.count)
        #expect(sentAt.contains(72_000) && sentAt.contains(75_600), "into the low and out of it")
        let gaps = zip(sentAt, sentAt.dropFirst()).map { $1 - $0 }
        #expect((gaps.max() ?? 0) <= 3600 && day - (sentAt.last ?? 0) <= 3600)
    }

    @Test func withNoUpdatesLeftNoneIsAskedFor() {
        var budget = ComplicationBudget()
        let reading = Timed(RemoteProtocol.GlucoseReading(mgdl: 50, trend: .flat, backup: false), at: 0)
        expect(!budget.isDue(reading, updatesLeft: 0, secondsLeftToday: 100, now: date(0)))
        expect(!budget.isDue(nil, updatesLeft: 5, secondsLeftToday: 100, now: date(0)))
    }
}
