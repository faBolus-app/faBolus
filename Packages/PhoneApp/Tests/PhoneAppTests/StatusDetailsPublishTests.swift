import Foundation
import Testing
import StatusContent
import faBolusCore

@testable import Alerts
@testable import PhoneApp

/// What the app publishes for the Siri and Shortcuts actions, beside what the widgets draw: the pump link
/// and pairing, the last bolus with its units asked for and delivered, whether a bolus's outcome is
/// unconfirmed, the alert list most severe first, the pump's CGM, and the day of glucose.
@MainActor
@Suite struct StatusDetailsPublishTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func publish(
        _ pump: PumpState, history: [GlucoseReading] = [], paired: Bool = true, alerts: [ActiveAlert] = [],
        block: BolusBlock? = nil
    ) throws -> StatusSnapshot.Details {
        let suite = "status-details-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let snapshot = StatusPublisher.snapshot(
            display: pump, provenance: .pump, sourceName: nil, history: history, lastAutoCorrection: nil,
            settings: AppSettings(defaults: defaults), freshness: .standard, paired: paired, alerts: alerts,
            bolusBlock: block, now: t0)
        return try #require(snapshot.details)
    }

    func alert(_ id: String, _ severity: AlertSeverity, pump: Bool = false) -> ActiveAlert {
        ActiveAlert(
            AlertRequest(
                identifier: id, category: pump ? .pumpAlert : .pumpDisconnect, severity: severity, level: .active,
                title: id, body: "\(id) body",
                pumpAlert: pump ? PumpAlert(id: 2, kind: .alert, title: id, remoteClear: .available) : nil))
    }

    @Test func thePumpsReadingsArePublishedWithTheirTimes() throws {
        var pump = PumpState()
        pump.link = .connected
        let bolus = DoseEntry(startDate: t0.addingTimeInterval(-600), programmedUnits: 2.5, deliveredUnits: 2.1)
        pump.lastBolus = Observed(bolus, measuredAt: bolus.startDate, receivedAt: t0)
        pump.cgmDisplay = Observed(PumpCGMDisplay(state: .warmingUp, checkBG: false), measuredAt: t0, receivedAt: t0)
        pump.cgmSessionActive = Observed(true, measuredAt: t0, receivedAt: t0)
        pump.insulinPlus = Observed(true, measuredAt: t0, receivedAt: t0)
        let details = try publish(pump)
        #expect(details.link == .connected)
        #expect(details.paired)
        #expect(details.lastBolus?.value == bolus)
        #expect(details.lastBolus?.measuredAt == bolus.startDate)
        #expect(details.cgmDisplay?.value.state == .warmingUp)
        #expect(details.cgmSessionActive?.value == true)
        #expect(details.insulinPlus?.value == true)
        #expect(try publish(PumpState(), paired: false).paired == false)
    }

    /// The widgets get what the pump's plan decides low from, so they show low and empty as the dashboard
    /// does: a Mobi's gauge, a t:slim's low-insulin level. The units a Mobi's empty gauge shows are none.
    @Test func theCartridgeIsPublishedAsThePlanDecidesIt() throws {
        let suite = "status-cartridge-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func publish(_ model: PumpModel) -> StatusSnapshot {
            var pump = PumpState()
            pump.model = model
            pump.reservoirUnits = Observed(12, measuredAt: t0, receivedAt: t0)
            pump.cartridgeGauge = Observed(.empty, measuredAt: t0, receivedAt: t0)
            pump.insulinLowThresholdUnits = Observed(20, measuredAt: t0, receivedAt: t0)
            return StatusPublisher.snapshot(
                display: pump, provenance: .pump, sourceName: nil, history: [], lastAutoCorrection: nil,
                settings: AppSettings(defaults: defaults), freshness: .standard, now: t0)
        }
        let mobi = publish(.mobi)
        #expect(mobi.cartridgeGauge?.value == .empty && mobi.insulinLowThresholdUnits == nil)
        #expect(mobi.reservoirText(asOf: t0) == "0 U · Empty")
        let tslim = publish(.tslimX2)
        #expect(tslim.cartridgeGauge == nil && tslim.insulinLowThresholdUnits?.value == 20)
        #expect(tslim.reservoirText(asOf: t0) == "12 U · Low")
    }

    /// The newest bolus of the pump's history the phone holds, from any source.
    @Test func theNewestHistoryBolus() throws {
        let suite = "history-bolus-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boluses = [
            BolusMarker(date: t0.addingTimeInterval(-3600), units: 1),
            BolusMarker(date: t0.addingTimeInterval(-60), units: 2),
            BolusMarker(date: t0.addingTimeInterval(-1800), units: 3)
        ]
        let snapshot = StatusPublisher.snapshot(
            display: PumpState(), provenance: .pump, sourceName: nil, history: [], lastAutoCorrection: nil,
            settings: AppSettings(defaults: defaults), freshness: .standard, boluses: boluses, now: t0)
        #expect(snapshot.details?.historyBolus == RecordedBolus(at: t0.addingTimeInterval(-60), units: 2))
        // The Live Activity's Last bolus chip takes it too.
        #expect(snapshot.lastBolus?.value == 2)
        #expect(snapshot.lastBolus?.measuredAt == t0.addingTimeInterval(-60))
    }

    @Test func theAlertsAreMostSevereFirstKeepingTheListsOrder() throws {
        let details = try publish(
            PumpState(),
            alerts: [alert("a", .warning, pump: true), alert("b", .critical), alert("c", .warning), alert("d", .info)])
        #expect(details.alerts.map(\.title) == ["b", "a", "c", "d"])
        #expect(details.alerts.first?.body == "b body")
        #expect(details.alerts.map(\.fromPump) == [false, true, false, false])
    }

    /// Only a block that leaves a bolus's outcome in doubt is published as unconfirmed.
    @Test func anUnconfirmedOutcome() throws {
        #expect(try publish(PumpState(), block: .unknownOutcome(since: t0)).bolusOutcomeUnconfirmed)
        #expect(try publish(PumpState(), block: .ledgerUnreadable).bolusOutcomeUnconfirmed)
        #expect(try publish(PumpState(), block: .outcomeNotSaved).bolusOutcomeUnconfirmed)
        #expect(try !publish(PumpState(), block: .bolusInProgress).bolusOutcomeUnconfirmed)
        #expect(try !publish(PumpState(), block: .noDurableStore).bolusOutcomeUnconfirmed)
        #expect(try !publish(PumpState(), block: nil).bolusOutcomeUnconfirmed)
    }

    /// The day the chart and statistics card use, no reading from the future and none older than a day.
    @Test func theDayOfGlucose() throws {
        let history = (0..<300).map { GlucoseReading(date: t0.addingTimeInterval(Double($0 - 295) * 300), mgdl: 100) }
        let day = try publish(PumpState(), history: history).day
        #expect(day.allSatisfy { $0.t <= t0 && $0.t >= t0.addingTimeInterval(-24 * 3600) })
        #expect(day.count == 289)
        #expect(day.first.map { $0.t < day.last!.t } == true)
    }
}

/// A launch has read nothing from the pump yet: what the last process published stays, aged on its own
/// times, until the pump is read, so a Siri answer after iOS launches the app isn't "no reading".
@MainActor
@Suite struct LaunchCarryTests {
    @Test func theLastReadingsStayUntilThePumpIsRead() async throws {
        let phone = Phone()
        let store = StatusSnapshotStore(defaults: phone.settings)
        let then = phone.mock.clock.date.addingTimeInterval(-1800)
        let bolus = DoseEntry(startDate: then, programmedUnits: 2)
        store.save(
            StatusSnapshot(
                glucose: Observed(PumpGlucose(mgdl: 142, trend: .flat), measuredAt: then, receivedAt: then),
                insulinOnBoard: Observed(1.1, measuredAt: then, receivedAt: then),
                lastBolus: Observed(
                    2, measuredAt: then, receivedAt: then), connected: true, publishedAt: then,
                details: StatusSnapshot.Details(
                    link: .connected, paired: true, lastBolus: Observed(bolus, measuredAt: then, receivedAt: then))))
        phone.mock.pump.inRange = false
        let model = await phone.launch()
        let carried = try #require(store.load())
        #expect(carried.glucose?.value.mgdl == 142)
        #expect(carried.glucose?.measuredAt == then)
        #expect(carried.insulinOnBoard?.value == 1.1)
        #expect(carried.details?.lastBolus?.value == bolus)
        #expect(!carried.connected)
        // Judged stale on its own time, never current.
        #expect(GlucoseReport(carried, now: model.now).state == .stale)
        await model.shutdown()
    }

    @Test func nothingIsCarriedWithoutAPairing() async throws {
        let phone = Phone()
        let store = StatusSnapshotStore(defaults: phone.settings)
        let then = phone.mock.clock.date.addingTimeInterval(-1800)
        store.save(
            StatusSnapshot(
                glucose: Observed(PumpGlucose(mgdl: 142, trend: .flat), measuredAt: then, receivedAt: then),
                publishedAt: then))
        let model = await phone.launch(paired: false)
        #expect(store.load()?.glucose == nil)
        await model.shutdown()
    }

    @Test func aReadOfThePumpEndsTheCarry() async throws {
        let phone = Phone()
        let store = StatusSnapshotStore(defaults: phone.settings)
        let then = phone.mock.clock.date.addingTimeInterval(-1800)
        store.save(
            StatusSnapshot(
                reservoirUnits: Observed(55, measuredAt: then, receivedAt: then), connected: true, publishedAt: then))
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.reservoirUnits != nil })
        let read = try #require(store.load()?.reservoirUnits)
        #expect(read.measuredAt != then)
        #expect(read.value == model.pump.reservoirUnits?.value)
        await model.shutdown()
    }
}

/// Whether a Siri or Shortcuts action may wait for the pump's first reads: only in a launch's first
/// moments, with a pump paired.
@MainActor
@Suite struct FirstPumpReadTests {
    @Test func onlyInTheLaunchsFirstMoments() async {
        let phone = Phone()
        phone.mock.pump.inRange = false
        let model = await phone.launch()
        #expect(model.isAwaitingFirstPumpRead)
        phone.mock.clock.advance(by: AppModel.firstReadWindow)
        #expect(!model.isAwaitingFirstPumpRead)
        await model.shutdown()
    }

    @Test func noPumpNoWait() async {
        let phone = Phone()
        let model = await phone.launch(paired: false)
        #expect(!model.isAwaitingFirstPumpRead)
        await model.shutdown()
    }

    /// After a relaunch the last Control-IQ read is kept with who started its activity, and a newer read brings its own.
    @Test func whoStartedAnActivityIsKeptWithItsRead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func read(_ activity: ControlIQActivity) -> Observed<ControlIQStatus> {
            Observed(ControlIQStatus(isEnabled: true, activity: activity), measuredAt: now, receivedAt: now)
        }
        let before = StatusSnapshot(controlIQ: read(.sleep), publishedAt: now, controlIQAutomated: .sleep)
        let relaunched = StatusPublisher.carrying(before, into: StatusSnapshot(publishedAt: now))
        #expect(relaunched.controlIQ?.value.activity == .sleep && relaunched.controlIQAutomated == .sleep)
        let newer = StatusPublisher.carrying(before, into: StatusSnapshot(controlIQ: read(.sleep), publishedAt: now))
        #expect(newer.controlIQAutomated == nil)
    }
}
