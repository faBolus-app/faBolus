import Foundation
import Testing
import faBolusCore

@testable import Alerts

/// The pump alarm shown full screen in the app, on a pump whose alarms the phone sounds, until it is acknowledged.
/// It only shows: the notification and its repeat are posted as before, and acknowledging it is the alert's
/// acknowledgement.
@Suite struct FullScreenAlarmTests {
    static let alarm = PumpAlert(id: 3, kind: .alarm, title: "Occlusion", detail: "Check the site")
    static let secondAlarm = PumpAlert(id: 8, kind: .alarm, title: "Empty cartridge")
    static let alert = PumpAlert(id: 5, kind: .alert, title: "Low insulin", detail: "20 U left")
    static let reminder = PumpAlert(id: 7, kind: .reminder, title: "Site change")
    static let cgmAlert = PumpAlert(id: 2, kind: .cgmAlert, title: "High glucose")
    static let malfunction = PumpAlert(
        id: 5, kind: .alarm, title: "Malfunction", isDismissable: false, malfunctionCode: 5)
    static var alarmId: String { AlertEngine.pumpAlertIdentifier(alarm) }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// An engine under `ceiling` holding `alerts`, with `policy`.
    func held(
        ceiling: AlertEscalation = .critical, policy: AlertPolicy = AlertPolicy(), alerts: [PumpAlert]
    ) -> AlertEngine {
        var engine = AlertEngine(policy: policy)
        engine.handle(.escalationCeiling(ceiling), now: Self.now)
        engine.handle(.pump(.alertsChanged(alerts)), now: Self.now)
        return engine
    }

    @Test func aMobiAlarmShowsFullScreenBesideItsNotification() {
        let engine = held(alerts: [Self.alarm])
        #expect(engine.fullScreenAlarm == FullScreenAlarm(identifier: Self.alarmId, alert: Self.alarm))
        #expect(engine.fullScreenAlarm?.title == "Occlusion")
        #expect(engine.fullScreenAlarm?.body == "Check the site")
        // The notification and its repeat are held as without it.
        #expect(engine.state.posted[Self.alarmId] != nil)
        #expect(engine.state.posted[AlertEngine.repeatIdentifier(Self.alarmId)] != nil)
    }

    /// A pump with its own screen sounds its own alarms: nothing shows full screen in the app.
    @Test func aPumpWithItsOwnScreenShowsNone() {
        let engine = held(ceiling: PumpCapabilities.tslimX2.maxAlertEscalation, alerts: [Self.alarm])
        #expect(engine.fullScreenAlarm == nil)
    }

    /// Only an alarm: an alert, a reminder and a CGM alert don't, and a malfunction has its own message.
    @Test func onlyAnAlarmShows() {
        #expect(held(alerts: [Self.alert, Self.reminder, Self.cgmAlert]).fullScreenAlarm == nil)
        #expect(held(alerts: [Self.malfunction]).fullScreenAlarm == nil)
        #expect(held(alerts: [Self.malfunction, Self.alert, Self.alarm]).fullScreenAlarm?.alert == Self.alarm)
    }

    /// Acknowledged, it goes, and the next alarm the pump reports shows; the notification stays while the pump
    /// reports the alarm, and only its repeat stops.
    @Test func acknowledgingItShowsTheNext() {
        var engine = held(alerts: [Self.alarm, Self.secondAlarm])
        #expect(engine.fullScreenAlarm?.alert == Self.alarm)
        engine.handle(.acknowledged(Self.alarmId), now: Self.now)
        #expect(engine.fullScreenAlarm?.alert == Self.secondAlarm)
        #expect(engine.state.posted[Self.alarmId] != nil)
        #expect(engine.state.posted[AlertEngine.repeatIdentifier(Self.alarmId)] == nil)
        engine.handle(.acknowledged(AlertEngine.pumpAlertIdentifier(Self.secondAlarm)), now: Self.now)
        #expect(engine.fullScreenAlarm == nil)
    }

    /// Acknowledging from its notification's repeat is acknowledging it, here too.
    @Test func acknowledgingTheRepeatCloses() {
        var engine = held(alerts: [Self.alarm])
        engine.handle(.acknowledged(AlertEngine.repeatIdentifier(Self.alarmId)), now: Self.now)
        #expect(engine.fullScreenAlarm == nil)
    }

    /// With pump notifications turned off it still shows, notified too, as it can only be cleared from the phone; a
    /// later read that still has the alarm doesn't bring the screen back.
    @Test func itShowsWithPumpNotificationsOff() {
        var policy = AlertPolicy()
        policy.setOn(false, for: .pumpAlert)
        var engine = held(policy: policy, alerts: [Self.alarm])
        #expect(engine.state.posted[Self.alarmId] != nil)
        #expect(engine.fullScreenAlarm?.alert == Self.alarm)
        engine.handle(.acknowledged(Self.alarmId), now: Self.now)
        #expect(engine.fullScreenAlarm == nil)
        engine.handle(.pump(.alertsChanged([Self.alarm, Self.alert])), now: Self.now)
        #expect(engine.fullScreenAlarm == nil)
    }

    /// An alarm that ends and comes back is a new alarm: it shows again.
    @Test func anAlarmThatComesBackShowsAgain() {
        var engine = held(alerts: [Self.alarm])
        engine.handle(.acknowledged(Self.alarmId), now: Self.now)
        engine.handle(.pump(.alertsChanged([])), now: Self.now)
        engine.handle(.pump(.alertsChanged([Self.alarm])), now: Self.now)
        #expect(engine.fullScreenAlarm?.alert == Self.alarm)
    }

    /// An identifier the engine doesn't hold is ignored: it can't stop a later alarm showing.
    @Test func anUnknownIdentifierIsIgnored() {
        var engine = held(alerts: [])
        engine.handle(.acknowledged(Self.alarmId), now: Self.now)
        #expect(engine.state.acknowledged.isEmpty)
        engine.handle(.pump(.alertsChanged([Self.alarm])), now: Self.now)
        #expect(engine.fullScreenAlarm?.alert == Self.alarm)
    }

    /// The coordinator's snapshot carries it, and its acknowledgement closes it.
    @Test func theSnapshotCarriesIt() async {
        let h = await Harness.launch(before: { await $0.escalationCeilingChanged(.critical) })
        await h.send(.alertsChanged([Self.alarm]))
        #expect(await h.coordinator.snapshot.fullScreenAlarm?.identifier == Self.alarmId)
        await h.coordinator.acknowledge(Self.alarmId)
        #expect(await h.coordinator.snapshot.fullScreenAlarm == nil)
        #expect(await h.scheduler.held[Self.alarmId] != nil)
    }
}
