import Foundation
import PumpScript
import TandemBLE
import TandemLink
import Testing
import faBolusCore

@testable import PhoneApp

/// The diagnostics export. Ported from the old app's `DiagnosticsBundleTests` and
/// `CgmArbiterDiagnosticsTests`: every section is there, it says where the glucose on screen comes from,
/// and it never carries a glucose value or the pairing code.
@MainActor
@Suite struct DiagnosticsTests {
    @Test func theExportHasEverySectionAndNoGlucoseOrCode() async {
        let phone = Phone()
        phone.mock.pump.glucose = (247, 60)
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.glucose?.value.mgdl == 247 })
        let text = await model.diagnostics()
        for heading in ["## Pump", "## Pump link", "## Watch link", "## Alerts", "## Bolus ledger", "## Other"] {
            #expect(text.contains(heading), "\(heading)")
        }
        #expect(text.contains("Glucose shown from: pump"))
        #expect(!text.contains("247"), "a glucose value in the export")
        #expect(!text.contains(ScriptedPump.code), "the pairing code in the export")
        await model.shutdown()
    }

    /// While a backup source supplies the glucose, the export names it and why the pump's didn't.
    @Test func theExportNamesTheBackupSourceAndWhy() {
        let bundle = DiagnosticsBundle(
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000), appVersion: "test", pairing: nil,
            pump: PumpState(), link: LinkState(), linkNow: 0, watch: nil, alerts: nil, ledger: RemoteBolusLedger(),
            glucoseProvenance: .failover(sourceID: "dexcom-g6-ble", reason: .pumpStale),
            backupSourceID: "dexcom-g6-ble", backup: nil, historySync: .idle(lastSynced: nil), logbookCount: 0)
        #expect(bundle.text.contains("Glucose shown from: dexcom-g6-ble (pumpStale)"))
    }

    /// A pump alarm's way to the watch is timed step by step, with nothing that says which alarm it is.
    @Test func theExportTimesEachAlertsWayToTheWatch() async {
        let phone = Phone()
        let time = CountedBackgroundTime()
        let model = await phone.launch(adjust: { $0.watchBackgroundTime = time })
        phone.watch.connect()
        await phone.settle(model)
        phone.mock.pump.alertBitmap = 1
        #expect(await phone.until(model) { model.watch?.telemetry.alertTimings.last?.deliveredAt != nil })
        let line = await model.diagnostics().split(separator: "\n").first { $0.contains("given to the link") }
        #expect(line?.contains("warning: given to the link +") == true, "\(line ?? "none")")
        #expect(line?.contains("tries 1, delivered +") == true, "\(line ?? "none")")
        #expect(line?.contains("insulin") == false)
        // It asked for time to finish the send, and gave it back.
        #expect(time.begun == 1)
        #expect(time.running == 0)
        await model.shutdown()
    }
}

/// Background time handed out and taken back, counted; `expire` ends it as iOS does.
@MainActor
final class CountedBackgroundTime: LinkBackgroundTime {
    final class Token: LinkClockToken {
        var onCancel: (() -> Void)?
        func cancel() {
            onCancel?()
            onCancel = nil
        }
    }
    var begun = 0
    var running = 0
    private var ending: (@MainActor () -> Void)?

    func begin(ending: @escaping @MainActor () -> Void) -> (any LinkClockToken)? {
        begun += 1
        running += 1
        self.ending = ending
        let token = Token()
        token.onCancel = { [weak self] in self?.running -= 1 }
        return token
    }

    func expire() {
        running -= 1
        ending?()
        ending = nil
    }
}

@MainActor
@Suite struct WatchAlertBackgroundTimeTests {
    /// One alert that can't get through gets the time once; another alert gets its own.
    @Test func eachAlertGetsTheTimeOnce() {
        let time = CountedBackgroundTime()
        let alerts = WatchAlertBackgroundTime(time)
        alerts.follow(["a"], connected: true)
        alerts.follow(["a"], connected: true)
        #expect(time.begun == 1 && time.running == 1)
        time.expire()
        for _ in 0..<10 { alerts.follow(["a"], connected: true) }
        #expect(time.begun == 1)
        alerts.follow(["a", "b"], connected: true)
        #expect(time.begun == 2 && time.running == 1)
        alerts.follow([], connected: true)
        #expect(time.running == 0)
        // Raised again after it was delivered or cleared: a new one.
        alerts.follow(["a"], connected: true)
        #expect(time.begun == 3)
    }

    @Test func aWatchOutOfReachIsNotWaitedFor() {
        let time = CountedBackgroundTime()
        let alerts = WatchAlertBackgroundTime(time)
        alerts.follow(["a"], connected: false)
        #expect(time.begun == 0)
        alerts.follow(["a"], connected: true)
        alerts.follow(["a"], connected: false)
        #expect(time.begun == 1 && time.running == 0)
        alerts.follow(["a"], connected: true)
        #expect(time.begun == 1)
    }
}
