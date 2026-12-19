import Alerts
import Foundation
import HistoryStore
import PumpScript
import PumpSession
import RemoteHost
import RemoteProtocol
import TandemMessages
import Testing
import StatusContent
import faBolusCore

@testable import PhoneApp

@MainActor
@Suite struct LaunchTests {
    /// A background relaunch has no view at all (CoreBluetooth restoration): the launch alone reconnects to
    /// the stored pump, starts the alert pipeline and the watch host, and publishes for the widgets.
    @Test func launchWithNoViewReconnectsAndPublishes() async {
        let phone = Phone()
        let model = await phone.launch(appActive: false)
        #expect(await phone.until(model) { model.pump.link == .connected })
        #expect(model.pairing == MockPump.pairing)
        #expect(model.alertSnapshot != nil)
        #expect(model.watch?.config != nil)
        let saved = StatusSnapshotStore(defaults: phone.settings).load()
        #expect(saved?.connected == true)
        #expect(phone.reloads > 0)
        await model.shutdown()
    }

    /// A bolus record that can't be read at launch (a launch before the first unlock) blocks with its own
    /// banner. Once it reads, coming to the foreground adopts it: its unknown bolus blocks and shows the
    /// unknown-outcome banner instead, and "I checked the pump" there confirms only what was shown.
    @Test func aRecordThatBecomesReadableIsAdoptedAndShown() async throws {
        let phone = Phone()
        let url = phone.directory.appendingPathComponent("bolus-ledger.json")
        let request = DoseRequest(id: "lost", origin: .phone, shape: .now(units: 1))
        do {
            let earlier = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
            _ = try await earlier.begin(request)
            try await earlier.markAccepted(request.ledgerKey, bolusId: 9, pumpKey: "tandem|1693")
        }
        let saved = try Data(contentsOf: url)
        try Data("unreadable for now".utf8).write(to: url)
        let model = await phone.launch()
        #expect(model.bolusBlock == .ledgerUnreadable)
        #expect(await phone.until(model) { model.alertSnapshot?.banners.contains(.bolusRecordUnreadable) == true })

        try saved.write(to: url)
        await phone.run(model, for: 10)
        await model.sceneChanged(active: true)
        await phone.settle(model)
        guard case .unknownOutcome = model.bolusBlock else {
            Issue.record("expected the adopted record's unknown outcome, got \(String(describing: model.bolusBlock))")
            return
        }
        #expect(model.alertSnapshot?.banners.contains(.bolusRecordUnreadable) == false)
        #expect(model.alertSnapshot?.banners.contains(.unknownBolusOutcome) == true)
        await model.confirmUnknownOutcomesOnPump([])
        #expect(model.bolusBlock != nil)
        await model.confirmUnknownOutcomesOnPump(await model.unresolvedOutcomes().map(\.key))
        #expect(model.bolusBlock == nil)
        await model.shutdown()
    }

    /// A record that stays unreadable is replaced by the unreadable banner's own "I checked the pump".
    @Test func confirmingAnUnreadableRecordLetsBolusingGoOn() async throws {
        let phone = Phone()
        try Data("unreadable for good".utf8).write(to: phone.directory.appendingPathComponent("bolus-ledger.json"))
        let model = await phone.launch()
        #expect(model.bolusBlock == .ledgerUnreadable)
        await model.confirmUnreadableRecordOnPump()
        #expect(model.bolusBlock == nil)
        await phone.settle(model)
        #expect(model.alertSnapshot?.banners.contains(.bolusRecordUnreadable) == false)
        await model.shutdown()
    }

    /// On a pump with no screen there is nothing for the user to check: the record is replaced only once a
    /// fresh read of the pump shows no bolus running, an extended bolus's later part included.
    @Test func aMobisUnreadableRecordIsReplacedOnlyWithNoBolusRunning() async throws {
        let phone = Phone(profile: .mobi())
        try Data("unreadable for good".utf8).write(to: phone.directory.appendingPathComponent("bolus-ledger.json"))
        phone.mock.pump.raisesNotices = true
        phone.mock.pump.startExtended(id: 40, milliunits: 3000, seconds: 120)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        #expect(model.bolusBlock == .ledgerUnreadable)
        var refusal: AppModel.UnreadableRecordRefusal? = .pumpNotRead
        await phone.driving(model) { refusal = await model.confirmUnreadableRecordOnPump() }
        #expect(refusal == .bolusRunning)
        #expect(model.bolusBlock == .ledgerUnreadable)

        await phone.run(model, for: 130)
        #expect(phone.mock.pump.activeExtended == nil)
        refusal = .pumpNotRead
        await phone.driving(model) { refusal = await model.confirmUnreadableRecordOnPump() }
        #expect(refusal == nil)
        #expect(model.bolusBlock == nil)
        await model.shutdown()
    }

    /// The logbook is saved with pump history and comes back at the next launch before any sync, and the
    /// watch's last auto-correction with it. Forgetting the pump clears it, then and after a relaunch.
    @Test func theLogbookSurvivesARelaunch() async {
        let phone = Phone()
        let pump = phone.mock.pump
        // A Control-IQ auto-correction (280, source 7) and a rejected auto-bolus (288).
        _ = pump.appendHistory(
            typeId: 280, at: pump.wallClockAtStart - 600,
            body: le16(12) + [0, 0, 7, 0] + [UInt8](repeating: 0, count: 12))
        _ = pump.appendHistory(typeId: 288, at: pump.wallClockAtStart - 300, body: [])
        let first = await phone.launch()
        #expect(await phone.until(first) { first.pump.link == .connected })
        await phone.run(first, for: 12)
        let sync = Task { await first.syncHistory() }
        await phone.run(first, for: 10)
        await phone.value(of: sync)
        await phone.settle(first)
        let logbook = first.logbook
        #expect(logbook.map(\.category) == [.couldNotDeliver, .autoCorrection])
        #expect(first.lastAutoCorrection != nil)
        await first.shutdown()

        let pagesBefore = pump.arrivals(of: HistoryLogRequest.self).count
        let second = await phone.launch()
        #expect(second.logbook == logbook)
        #expect(second.lastAutoCorrection == first.lastAutoCorrection)
        #expect(await second.session.historyEvents == logbook)
        #expect(pump.arrivals(of: HistoryLogRequest.self).count == pagesBefore)

        await second.forgetPump()
        #expect(second.logbook.isEmpty)
        await second.shutdown()
        let third = await phone.launch(paired: false)
        #expect(third.logbook.isEmpty)
        await third.shutdown()
    }

    /// Each launch keeps one day of glucose: a reading from 25 hours ago is gone, one from an hour ago stays.
    @Test func launchKeepsOneDayOfGlucose() async throws {
        let phone = Phone()
        let now = phone.mock.clock.date
        do {
            let store = try GlucoseHistoryStore(url: phone.historyURL)
            store.ingestGlucose(
                [
                    faBolusCore.GlucoseReading(date: now.addingTimeInterval(-25 * 3600), mgdl: 90),
                    faBolusCore.GlucoseReading(date: now.addingTimeInterval(-3600), mgdl: 140)
                ], sourceID: "pump", priority: 1, recordedAt: now)
        }
        let model = await phone.launch()
        let store = try #require(model.historyStore)
        let kept = store.glucose(in: now.addingTimeInterval(-48 * 3600)...now)
        #expect(kept.map(\.mgdl) == [140])
        await model.shutdown()
    }

    /// The watch's dismiss results name the pump's alerts, so forgetting the pump forgets them too, on disk.
    @Test func forgettingThePumpForgetsTheWatchsDismissResults() async throws {
        let phone = Phone()
        let file = FileDismissResultStore(url: FileDismissResultStore.url(in: phone.directory))
        try file.save([DismissResultPayload(requestId: "d1", alertId: "pumpalert-1-7", result: .cleared)])
        let model = await phone.launch()
        #expect(file.load().count == 1)
        await model.forgetPump()
        #expect(file.load().isEmpty)
        await model.shutdown()
    }

    /// Unpaired, the app scans, lists the pump and pairs with its code; the link comes up and the pairing
    /// is stored for the next launch.
    @Test func onboardingPairsAPump() async throws {
        let phone = Phone()
        let model = await phone.launch(paired: false)
        #expect(model.pairing == nil)
        await model.scanForPumps()
        #expect(await phone.until(model) { !model.pumpsFound.isEmpty })
        let found = try #require(model.pumpsFound.first)
        #expect(found.model == .tslimX2)
        let pairing = Task { try await model.pair(found, code: ScriptedPump.code) }
        #expect(await phone.until(model) { model.pump.link == .connected })
        await phone.value(of: pairing)
        #expect(await phone.until(model) { model.pairing?.trustedSerial == phone.mock.pump.serialNumber })
        await model.shutdown()
        let relaunched = await phone.launch(paired: false)
        #expect(relaunched.pairing?.peripheralID == ScriptedPump.peripheralID)
        await relaunched.shutdown()
    }

    /// A code the pump can't take is refused before anything is sent.
    @Test func aMalformedPairingCodeIsRefused() async {
        let phone = Phone()
        let model = await phone.launch(paired: false)
        await model.scanForPumps()
        #expect(await phone.until(model) { !model.pumpsFound.isEmpty })
        await #expect(throws: PumpSession.PairingRefusal.invalidCode) {
            try await model.pair(model.pumpsFound[0], code: "12")
        }
        #expect(model.pairing == nil)
        await model.shutdown()
    }
}
