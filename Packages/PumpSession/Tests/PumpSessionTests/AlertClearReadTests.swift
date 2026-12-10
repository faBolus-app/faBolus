import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PumpSession

/// A notification cleared on the pump leaves the phone's list even if the pump raises no notice for the
/// clear, which is unconfirmed: the scripted pump here raises none, the worst case. The list is read again
/// when the pump's log shows the clear, with the status reads while a notification shows, and on coming to
/// the foreground. Nothing is read on a timer while none shows, so the pump's battery pays nothing for it.
@MainActor
@Suite struct AlertClearReadTests {
    static let powerSource: UInt64 = 1 << 7

    func heldRig(
        alerts: UInt64 = powerSource, pump configure: @escaping (ScriptedPump) -> Void = { _ in },
        session change: (inout PumpSession.Configuration) -> Void = { _ in }
    ) async -> Rig {
        var configuration = PumpSession.Configuration()
        change(&configuration)
        let rig = Rig(
            configure: {
                $0.unsupportedReads = []
                $0.alertBitmap = alerts
                configure($0)
            }, configuration: configuration)
        await rig.startHeld()
        return rig
    }

    func showing(_ rig: Rig) async -> [Int] { (await rig.session.state.alerts?.value ?? []).map(\.id) }

    func clearedEventCame(_ rig: Rig) async -> Bool {
        await rig.events.contains {
            if case .alertsChanged(let alerts) = $0 { return alerts.isEmpty }
            return false
        }
    }

    func alertReads(_ rig: Rig) -> Int { rig.pump.arrivals(of: AlertStatusRequest.self).count }

    /// An Alert Cleared record (pumpX2 type 26, alert 7): the alert id at bytes 10...13.
    static let alertCleared: (typeId: Int, body: [UInt8]) = (26, [7] + [UInt8](repeating: 0, count: 15))

    /// The pump clears its alert with no notice and its log isn't synced: the next status read, which
    /// reads the kinds showing, finds it gone, and the phone's list follows.
    @Test func aClearWithNoNoticeGoesWithTheStatusReads() async {
        let rig = await heldRig(session: { $0.historySyncInterval = 60 * 60 })
        #expect(await showing(rig) == [7])
        rig.pump.alertBitmap = 0
        await rig.run(for: PumpSession.Configuration().statusInterval + 10, step: 5)
        #expect(await showing(rig).isEmpty)
        #expect(await clearedEventCame(rig))
    }

    /// The clear in the pump's log brings a read of the alerts at the next sync, about a minute, well inside
    /// the status interval.
    @Test func aClearInThePumpsLogReadsTheAlertsAgain() async {
        let rig = await heldRig(session: { $0.statusInterval = 60 * 60 })
        rig.pump.alertBitmap = 0
        rig.pump.appendHistory(typeId: Self.alertCleared.typeId, body: Self.alertCleared.body)
        await rig.run(for: 75, step: 1)
        #expect(await showing(rig).isEmpty)
        #expect(await clearedEventCame(rig))
    }

    /// Every kind of notification record counts: an alert raised with no notice is read from the log too.
    @Test func everyNotificationRecordKindCounts() {
        func event(_ typeId: Int) -> (any HistoryLogEvent)? {
            HistoryProjection.events([
                ScriptedPump.record(typeId: typeId, pumpTime: 1000, sequence: 1, body: [UInt8](repeating: 0, count: 16))
            ]).first
        }
        // Alert activated, cleared, acknowledged; alarm activated, cleared, acknowledged; reminder activated,
        // dismissed, snoozed; malfunction and its acknowledgement; a dismiss from a phone.
        for typeId in [4, 26, 27, 5, 28, 8, 25, 29, 30, 6, 7, 334] {
            guard let e = event(typeId) else {
                Issue.record("type \(typeId) isn't decoded")
                continue
            }
            #expect(HistoryProjection.isNotificationRecord(e), "type \(typeId)")
        }
        // A carb entry isn't one.
        if let carbs = event(48) { #expect(!HistoryProjection.isNotificationRecord(carbs)) }
    }

    /// A notification record from before this connection is already in the lists read on connecting: it
    /// costs no read.
    @Test func aRecordFromBeforeTheConnectionReadsNothing() async {
        let rig = await heldRig(
            alerts: 0,
            pump: { $0.appendHistory(typeId: 26, at: $0.wallClockAtStart - 60 * 60, body: Self.alertCleared.body) },
            session: { $0.statusInterval = 60 * 60 })
        let reads = alertReads(rig)
        await rig.run(for: 75, step: 1)
        #expect(alertReads(rig) == reads)
        // One from this connection, in the same log, does.
        rig.pump.appendHistory(typeId: 26, body: Self.alertCleared.body)
        await rig.run(for: 75, step: 1)
        #expect(alertReads(rig) == reads + 1)
    }

    /// With nothing showing, the alerts are on no timer: ten minutes of status reads and syncs read none.
    @Test func withNothingShowingNoAlertIsReadOnATimer() async {
        let rig = await heldRig(alerts: 0)
        let reads = alertReads(rig)
        let status = rig.pump.arrivals(of: HomeScreenMirrorRequest.self).count
        await rig.run(for: 10 * 60, step: 5)
        #expect(rig.pump.arrivals(of: HomeScreenMirrorRequest.self).count > status, "the status was read")
        #expect(alertReads(rig) == reads)
        #expect(rig.pump.arrivals(of: AlarmStatusRequest.self).count == 1, "only on connecting")
    }

    /// Only the kinds showing are read with the status: an alert showing reads the alerts, not the alarms.
    @Test func onlyTheKindsShowingAreReadWithTheStatus() async {
        let rig = await heldRig(session: { $0.historySyncInterval = 60 * 60 })
        let alarms = rig.pump.arrivals(of: AlarmStatusRequest.self).count
        let reads = alertReads(rig)
        await rig.run(for: PumpSession.Configuration().statusInterval + 10, step: 5)
        #expect(alertReads(rig) > reads)
        #expect(rig.pump.arrivals(of: AlarmStatusRequest.self).count == alarms)
    }

    /// Coming to the foreground reads the alerts.
    @Test func theForegroundReadsTheAlerts() async {
        let rig = await heldRig(session: { $0.statusInterval = 60 * 60 })
        rig.pump.alertBitmap = 0
        await rig.session.setAppActive(false)
        await rig.run(for: 2)
        let reads = alertReads(rig)
        await rig.session.setAppActive(true)
        await rig.run(for: 2)
        #expect(alertReads(rig) == reads + 1)
        #expect(await showing(rig).isEmpty)
        // Back again within the minute: no second read.
        await rig.session.setAppActive(false)
        await rig.session.setAppActive(true)
        await rig.run(for: 2)
        #expect(alertReads(rig) == reads + 1)
    }

    /// A clear from the phone: once the pump confirms it, the list without it is published at once.
    @Test func aClearFromThePhoneIsPublishedWhenThePumpConfirms() async throws {
        let rig = await heldRig()
        let alert = try #require(await rig.session.state.alerts?.value.first)
        let session = rig.session
        let dismiss = Task { await session.dismiss(alert) }
        await rig.run(for: 2)
        #expect(await rig.value(of: dismiss) == .cleared)
        #expect(await clearedEventCame(rig))
    }
}
