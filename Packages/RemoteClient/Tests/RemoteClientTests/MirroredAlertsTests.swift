import RemoteProtocol
import Testing

@testable import RemoteClient

@Suite struct MirroredAlertsTests {
    private func alert(_ id: String, _ intent: WatchIntentToken = .alert) -> AlertItem {
        AlertItem(id: id, title: id, body: "", severity: .warning, intent: intent, dismissable: true)
    }

    @Test func eachAlertIsAnnouncedOnceUntilItComesBack() {
        var a = MirroredAlerts()
        #expect(a.update([alert("low"), alert("quiet", .quiet)], now: time(0)).map(\.id) == ["low"])
        #expect(a.update([alert("low")], now: time(1)).isEmpty)
        #expect(a.update([], now: time(2)).isEmpty)
        #expect(a.update([alert("low")], now: time(3)).map(\.id) == ["low"])
    }

    /// One the pump confirmed cleared is hidden until the phone's reads catch up, but not for good.
    @Test func aClearedAlertIsHiddenForAMinuteAtMost() {
        var a = MirroredAlerts()
        _ = a.update([alert("low")], now: time(0))
        a.sending("low", requestId: "r1")
        #expect(a.notes["low"] == .sending)
        a.apply(.init(requestId: "other", alertId: "low", result: .cleared), now: time(1))
        #expect(a.items.count == 1, "another request's answer")
        a.apply(.init(requestId: "r1", alertId: "low", result: .cleared), now: time(1))
        #expect(a.items.isEmpty)
        #expect(a.update([alert("low")], now: time(2)).isEmpty)
        #expect(a.items.isEmpty)
        a.refresh(now: time(61))
        #expect(a.items.map(\.id) == ["low"])
    }

    /// The phone sends no reply to an acknowledgement, and the alert may stay listed: it doesn't say "sending" on.
    @Test func anAnswerWithNoReplyIsDoneWhenItArrives() {
        var a = MirroredAlerts()
        _ = a.update([alert("unknown")], now: time(0))
        a.sending("unknown", requestId: "r1")
        a.arrived("r1")
        #expect(a.notes["unknown"] == nil && a.items.count == 1)
    }

    @Test func aFailedClearSaysSo() {
        var a = MirroredAlerts()
        _ = a.update([alert("low")], now: time(0))
        a.sending("low", requestId: "r1")
        a.failed("r1")
        #expect(a.notes["low"] == .notSent)
        a.sending("low", requestId: "r2")
        a.apply(.init(requestId: "r2", alertId: "low", result: .refused), now: time(1))
        #expect(a.notes["low"] == .refused && a.items.count == 1)
    }
}
