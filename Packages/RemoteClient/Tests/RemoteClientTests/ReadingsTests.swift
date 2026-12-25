import Foundation
import RemoteProtocol
import Testing

@testable import RemoteClient

/// The chart's readings, from the phone's statuses and its history.
@MainActor
@Suite struct ReadingsTests {
    final class Phone: ClientTransport {
        private var remote: (@MainActor (ClientTransportEvent) -> Void)?
        func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) { remote = handler }
        func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool { true }
        func say(_ message: RemoteMessage) { remote?(.received(message.wire)) }
    }

    private let phone = Phone()
    private let mac: RemoteClient

    init() {
        mac = RemoteClient(transport: phone, store: MemoryStore(), appVersion: "test") { time(0) }
        mac.start()
    }

    /// A status whose reading, `mgdl`, was measured `at` seconds after `start`, sent a minute later.
    private func say(_ mgdl: Int, at: Int, sent: Int? = nil) {
        let sentAt = start + (sent ?? at + 60)
        phone.say(.status(status(mgdl: mgdl, glucoseAge: sentAt - start - at, sentAt: sentAt)))
    }

    private func sayHistory(_ points: [(at: Int, mgdl: Int)]) {
        phone.say(.history(.newest(points.map { .init(at: start + $0.at, mgdl: $0.mgdl) }, sentAt: start)))
    }

    private var shown: [Int] { mac.readings.map { $0.at - start } }

    /// Each time the phone reads the pump's clock again the same reading comes placed a little differently.
    @Test func aReadingPlacedAgainIsHeldOnce() {
        for (sent, at) in [(60, 0), (120, 2), (180, 1), (240, 11)] { say(150, at: at, sent: sent) }
        say(155, at: 300)
        #expect(shown == [11, 300])
        #expect(mac.readings.map(\.mgdl) == [150, 155])
    }

    /// The history holds the sensor's own times, some seconds from the pump's, and fills what was missed.
    @Test func theHistoryFillsWhatWasMissedAndRepeatsNothing() {
        say(100, at: 10)
        say(120, at: 1210)
        sayHistory([(0, 100), (300, 105), (600, 110), (900, 115), (1200, 120)])
        #expect(shown == [0, 300, 600, 900, 1200])
        say(120, at: 1212, sent: 1300)
        #expect(shown == [0, 300, 600, 900, 1212])
    }

    /// A sensor that reads every minute has each of its readings kept, and a day of them at most.
    @Test func closeReadingsAreAllKeptForADay() {
        for minute in 0..<5 { say(100 + minute, at: minute * 60) }
        #expect(shown == [0, 60, 120, 180, 240])
        say(130, at: 24 * 3600 + 90)
        #expect(shown == [120, 180, 240, 24 * 3600 + 90])
    }
}
