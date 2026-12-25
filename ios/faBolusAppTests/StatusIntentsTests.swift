import AppIntents
import Foundation
import Testing
import StatusContent
import faBolusCore

@testable import faBolus

/// The Siri and Shortcuts status actions, run as iOS runs them, from a snapshot the test supplies: each
/// hands Shortcuts the value its report judged, and a stale or missing value comes back empty, never as
/// current. The wording is `StatusContent`'s, tested there.
@MainActor
@Suite(.serialized) struct StatusIntentsTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func observed<V: Sendable>(_ value: V, age: TimeInterval) -> Observed<V> {
        Observed(value, measuredAt: now.addingTimeInterval(-age), receivedAt: now.addingTimeInterval(-age))
    }

    /// Runs `intent` against `snapshot` and returns the value it gives Shortcuts.
    func run<I: AppIntent, V: _IntentValue>(_ intent: I, _ snapshot: StatusSnapshot?, as: V.Type) async throws -> V? {
        StatusSource.load = { snapshot }
        StatusSource.now = { Self.now }
        StatusSource.pumpReadPending = { false }
        defer {
            StatusSource.load = { StatusSnapshotStore().load() }
            StatusSource.now = { Date() }
            StatusSource.pumpReadPending = { IntentHost.model?.isAwaitingFirstPumpRead ?? false }
        }
        let result = try await intent.perform()
        let container = try #require(result as? IntentResultContainer<V, Never, Never, IntentDialog>)
        return container.value
    }

    static func snapshot(glucoseAge: TimeInterval) -> StatusSnapshot {
        var s = StatusSnapshot(
            glucose: observed(PumpGlucose(mgdl: 124, trend: .falling), age: glucoseAge), connected: true,
            publishedAt: now,
            details: StatusSnapshot.Details(
                link: .connected, paired: true,
                alerts: [
                    StatusSnapshot.Alert(title: "Low insulin", body: "20 U left", severity: .warning, fromPump: true)
                ],
                day: (0..<36).map { StatusSnapshot.Point(t: now.addingTimeInterval(Double($0 - 35) * 300), mgdl: 150) })
        )
        s.insulinOnBoard = observed(1.5, age: 60)
        s.reservoirUnits = observed(120, age: 60)
        s.battery = observed(PumpBattery(percent: 64, isCharging: false), age: 60)
        s.basal = observed(.active(unitsPerHour: 0.8), age: 60)
        s.controlIQ = observed(ControlIQStatus(isEnabled: true, activity: .sleep), age: 60)
        return s
    }

    /// The quiet actions set what Quiet now sets, with the end chosen.
    @Test func quietActionsSetQuietNow() async throws {
        let model = await SnapshotFixture.model()
        let before = IntentHost.model
        IntentHost.model = model
        defer { IntentHost.model = before }
        let hour = TurnOnQuietIntent()
        hour.length = .oneHour
        _ = try await hour.perform()
        #expect(model.quietReason == .byHand(until: model.now.addingTimeInterval(3600)))
        let picked = TurnOnQuietIntent()
        picked.length = .time
        picked.time = model.now.addingTimeInterval(-3600)
        _ = try await picked.perform()
        // An hour ago by the clock is that time tomorrow.
        guard case .byHand(let end?) = model.quietReason else {
            Issue.record("no end")
            return
        }
        #expect(end > model.now && end <= model.now.addingTimeInterval(86400))
        let open = TurnOnQuietIntent()
        open.length = .untilOff
        _ = try await open.perform()
        #expect(model.quietReason == .byHand(until: nil))
        _ = try await TurnOffQuietIntent().perform()
        #expect(!model.isQuiet)
    }

    @Test func freshGlucose() async throws {
        let g = try #require(
            try await run(GetGlucoseIntent(), Self.snapshot(glucoseAge: 120), as: GlucoseReadingEntity.self))
        #expect(g.currentMgdl == 124)
        #expect(g.isCurrent == true)
        #expect(g.state == .current)
        #expect(g.trend == .fallingSlowly)
        #expect(g.ageMinutes == 2)
        #expect(g.source == "Pump CGM")
    }

    @Test func staleGlucoseHasNoCurrentValue() async throws {
        let g = try #require(
            try await run(GetGlucoseIntent(), Self.snapshot(glucoseAge: 1200), as: GlucoseReadingEntity.self))
        #expect(g.currentMgdl == nil)
        #expect(g.isCurrent == false)
        #expect(g.state == .stale)
        #expect(g.trend == nil)
        #expect(g.lastMgdl == 124)
        #expect(g.ageMinutes == 20)
        #expect(g.summary?.contains("stale") == true)
    }

    /// Just after faBolus starts, an action waits for the pump's first reads instead of answering from the
    /// last process's snapshot.
    @Test func justAfterALaunchTheFirstReadIsWaitedFor() async throws {
        var loads = 0
        // The last process's snapshot: nothing current, so the wait goes on until the first reads arrive.
        var stale = Self.snapshot(glucoseAge: 1200)
        stale.insulinOnBoard = Self.observed(1.5, age: 1200)
        let fresh = Self.snapshot(glucoseAge: 30)
        StatusSource.load = {
            loads += 1
            return loads < 3 ? stale : fresh
        }
        StatusSource.now = { Self.now }
        StatusSource.pumpReadPending = { true }
        StatusSource.sleep = { _ in }
        defer {
            StatusSource.load = { StatusSnapshotStore().load() }
            StatusSource.now = { Date() }
            StatusSource.pumpReadPending = { IntentHost.model?.isAwaitingFirstPumpRead ?? false }
            StatusSource.sleep = { try? await Task.sleep(for: .seconds($0)) }
        }
        let result = try await GetGlucoseIntent().perform()
        let g = try #require(
            (result as? IntentResultContainer<GlucoseReadingEntity, Never, Never, IntentDialog>)?.value)
        #expect(g.currentMgdl == 124)
        #expect(loads == 3)
    }

    @Test func missingData() async throws {
        let g = try #require(try await run(GetGlucoseIntent(), nil, as: GlucoseReadingEntity.self))
        #expect(g.currentMgdl == nil)
        #expect(g.state == .noReading)
        #expect(g.summary == StatusReports.noSnapshot)
        #expect(try await run(GetInsulinOnBoardIntent(), nil, as: Double?.self) == .some(nil))
        #expect(try await run(GetAlertsIntent(), nil, as: [PhoneAlertEntity].self)?.isEmpty == true)
        #expect(try await run(GetPumpConnectionIntent(), nil, as: Bool.self) == false)
        let stats = try #require(try await run(GetTimeInRangeIntent(), nil, as: GlucoseStatisticsEntity.self))
        #expect(stats.readings == 0)
        #expect(stats.timeInRange == nil)
    }

    @Test func pumpValues() async throws {
        let s = Self.snapshot(glucoseAge: 60)
        #expect(try await run(GetInsulinOnBoardIntent(), s, as: Double?.self) == 1.5)
        #expect(try await run(GetInsulinRemainingIntent(), s, as: Double?.self) == 120)
        #expect(try await run(GetPumpBatteryIntent(), s, as: Int?.self) == 64)
        #expect(try await run(GetBasalIntent(), s, as: Double?.self) == 0.8)
        #expect(try await run(GetControlIQIntent(), s, as: ControlIQAppEnum?.self) == .sleep)
        #expect(try await run(GetPumpConnectionIntent(), s, as: Bool.self) == true)
    }

    /// Read 20 minutes ago, past every pump window: nothing comes back as current.
    @Test func stalePumpValuesComeBackEmpty() async throws {
        var s = Self.snapshot(glucoseAge: 60)
        s.insulinOnBoard = Self.observed(1.5, age: 1200)
        s.reservoirUnits = Self.observed(120, age: 1200)
        s.battery = Self.observed(PumpBattery(percent: 64, isCharging: false), age: 1200)
        s.basal = Self.observed(.active(unitsPerHour: 0.8), age: 1200)
        s.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .sleep), age: 1200)
        #expect(try await run(GetInsulinOnBoardIntent(), s, as: Double?.self) == .some(nil))
        #expect(try await run(GetInsulinRemainingIntent(), s, as: Double?.self) == .some(nil))
        #expect(try await run(GetPumpBatteryIntent(), s, as: Int?.self) == .some(nil))
        #expect(try await run(GetBasalIntent(), s, as: Double?.self) == .some(nil))
        #expect(try await run(GetControlIQIntent(), s, as: ControlIQAppEnum?.self) == .some(nil))
        let status = try #require(try await run(GetStatusIntent(), s, as: PumpStatusEntity.self))
        #expect(status.currentGlucose == 124)
        #expect(status.insulinOnBoard == nil)
        #expect(status.basalState == nil)
    }

    @Test func suspendedBasalHasNoRate() async throws {
        var s = Self.snapshot(glucoseAge: 60)
        s.basal = Self.observed(.suspended, age: 60)
        #expect(try await run(GetBasalIntent(), s, as: Double?.self) == .some(nil))
        let status = try #require(try await run(GetStatusIntent(), s, as: PumpStatusEntity.self))
        #expect(status.basalState == .suspended)
        #expect(status.basalRate == nil)
    }

    @Test func alertsHistoryAndStatus() async throws {
        let s = Self.snapshot(glucoseAge: 60)
        let alerts = try #require(try await run(GetAlertsIntent(), s, as: [PhoneAlertEntity].self))
        #expect(alerts.map(\.title) == ["Low insulin"])
        #expect(alerts.first?.severity == .warning)
        #expect(alerts.first?.fromPump == true)

        let readings = GetGlucoseReadingsIntent()
        readings.hours = 1
        #expect(try await run(readings, s, as: [GlucosePointEntity].self)?.count == 13)

        let range = GetTimeInRangeIntent()
        range.hours = 24
        let stats = try #require(try await run(range, s, as: GlucoseStatisticsEntity.self))
        #expect(stats.readings == 36)
        #expect(stats.timeInRange == 100)

        let status = try #require(try await run(GetStatusIntent(), s, as: PumpStatusEntity.self))
        #expect(status.alertCount == 1)
        #expect(status.controlIQ == .sleep)
        #expect(status.pumpConnected == true)
        #expect(status.updatedAt == Self.now)
    }
}
