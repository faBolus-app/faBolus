import Foundation
import HueLights
import Synchronization
import Testing
import faBolusCore

@testable import PhoneApp

private final class MemorySecrets: SecretStore {
    let values = Mutex<[String: String]>([:])
    func secret(for account: String) -> String? { values.withLock { $0[account] } }
    func setSecret(_ value: String?, for account: String) throws { values.withLock { $0[account] = value } }
}

@MainActor
@Suite(.serialized) struct HueLightsModelTests {
    let domain = "hue-\(UUID().uuidString)"

    func store() throws -> HueStore {
        HueStore(defaults: try #require(UserDefaults(suiteName: domain)), secrets: MemorySecrets())
    }

    func cleanUp() { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }

    /// Waits for the controller to have taken in what the model handed it without waiting.
    func look(_ model: HueLightsModel, becomes expected: HueLook) async -> Bool {
        for _ in 0..<200 {
            await model.controller.settled()
            if await model.controller.currentStatus.look == expected { return true }
            await Task.yield()
        }
        return false
    }

    @Test func choicesAreSaved() throws {
        defer { cleanUp() }
        let s = try store()
        let model = HueLightsModel(store: s)
        let bedroom = HueTarget(kind: .room, resourceID: "r1", name: "Bedroom")
        model.settings.enabled = true
        model.setChosen(bedroom, true)
        model.setChosen(bedroom, true)
        #expect(model.settings.targets == [bedroom])
        #expect(HueLightsModel(store: s).settings == model.settings)
        model.setChosen(bedroom, false)
        #expect(HueLightsModel(store: s).settings.targets.isEmpty)
    }

    @Test func theCurrentGlucoseReachesTheLights() async throws {
        defer { cleanUp() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = HueLightsModel(store: try store(), clock: { now })
        var settings = HueSettings()
        settings.enabled = true
        settings.targets = [HueTarget(kind: .light, resourceID: "l1", name: "Lamp")]
        settings.dayMode = .glucose
        settings.dayBrightness = 50
        model.settings = settings
        let fresh = Observed(PumpGlucose(mgdl: 210, trend: nil), measuredAt: now - 60, receivedAt: now - 55)
        model.statusChanged(PhoneStatus(glucose: fresh, freshness: .standard, conditions: [], now: now))
        #expect(await look(model, becomes: .lit(.yellow, brightness: 50)))
        let stale = Observed(PumpGlucose(mgdl: 210, trend: nil), measuredAt: now - 900, receivedAt: now - 900)
        model.statusChanged(PhoneStatus(glucose: stale, freshness: .standard, conditions: [], now: now))
        #expect(await look(model, becomes: .lit(.white, brightness: 10)))
    }

    @Test func aPumpAlertLightsWhateverTheNotificationSettings() async throws {
        defer { cleanUp() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = HueLightsModel(store: try store(), clock: { now })
        var settings = HueSettings()
        settings.enabled = true
        settings.targets = [HueTarget(kind: .light, resourceID: "l1", name: "Lamp")]
        settings.dayMode = .alerts
        settings.nightByManualSwitch = true
        model.settings = settings
        let high = PumpAlert(id: 2, kind: .cgmAlert, title: "High glucose")
        model.statusChanged(PhoneStatus(glucose: nil, freshness: .standard, conditions: [.pumpAlert(high)], now: now))
        #expect(await look(model, becomes: .lit(.orange, brightness: HueLook.faintest)))
    }

    @Test func theMockPumpNeverReachesTheLights() async throws {
        defer { cleanUp() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = HueLightsModel(store: try store(), disabled: true, clock: { now })
        var settings = HueSettings()
        settings.enabled = true
        settings.targets = [HueTarget(kind: .light, resourceID: "l1", name: "Lamp")]
        settings.dayMode = .glucose
        model.settings = settings
        let fresh = Observed(PumpGlucose(mgdl: 50, trend: nil), measuredAt: now - 60, receivedAt: now - 55)
        model.statusChanged(PhoneStatus(glucose: fresh, freshness: .standard, conditions: [], now: now))
        for _ in 0..<50 { await Task.yield() }
        await model.controller.settled()
        #expect(await model.controller.currentStatus.look == .release)
        model.pair(host: "192.168.1.2")
        #expect(model.pairing != .idle)
        if case .waitingForButton = model.pairing { Issue.record("the mock must not pair") }
    }

    @Test func aFocusFilterTurnsNightOn() async throws {
        defer { cleanUp() }
        let s = try store()
        let defaults = try #require(UserDefaults(suiteName: "focus-\(UUID().uuidString)"))
        let model = HueLightsModel(store: s, focusDefaults: defaults)
        model.start()
        defer { model.stop() }
        #expect(!model.focusAsksForNight)
        NightFocus(hueNight: true).save(defaults)
        // The notification task may not be listening yet: post until it hears.
        for _ in 0..<200 where !model.focusAsksForNight {
            NotificationCenter.default.post(name: NightFocus.changed, object: nil)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.focusAsksForNight)
    }

    @Test func noBridgeMeansNotPaired() async throws {
        defer { cleanUp() }
        let model = HueLightsModel(store: try store())
        model.start()
        defer { model.stop() }
        await model.controller.settled()
        #expect(model.bridge == nil)
        #expect(await model.controller.currentStatus.link == .notPaired)
    }
}

/// What the app tells its status readers: the alert engine's conditions, not the notifications showing.
@MainActor
@Suite struct PhoneStatusTests {
    @Test func readersGetTheConditionsNotTheNotifications() async throws {
        let phone = Phone()
        let url = phone.directory.appendingPathComponent("bolus-ledger.json")
        try Data("unreadable".utf8).write(to: url)
        let model = await phone.launch()
        #expect(await phone.until(model) { model.phoneStatus.conditions.contains(.bolusRecordUnreadable) })
        // An unreadable record is a banner, never a notification: only the conditions carry it.
        #expect(model.alertSnapshot?.active.contains { $0.title.contains("record") } != true)
        #expect(model.statusReaders.contains { $0 === model.hueLights })
    }
}
