import PhoneApp
import PumpScript
import SnapshotTesting
import SwiftUI
import Testing
import faBolusCore

@testable import faBolus

/// The backup and restore screens, light and dark, recorded as `ScreenSnapshotTests`' are.
@MainActor
@Suite(.serialized) struct BackupSnapshotTests {
    private func check<V: View>(
        _ name: String, _ view: V, height: CGFloat = 1100, testName: String = #function, line: UInt = #line
    ) {
        for dark in [false, true] {
            var config = ViewImageConfig.iPhone13Pro(.portrait)
            config.size = CGSize(width: config.size!.width, height: height)
            checkSnapshot(
                of: view.hosted(dark: dark), as: .image(on: config, precision: 0.99, perceptualPrecision: 0.98),
                named: "\(name)-\(dark ? "dark" : "light")", fileID: #fileID, file: #filePath, testName: testName,
                line: line, column: 1)
        }
    }

    /// `work`, with the scripted pump's clock running.
    private func driving<T>(_ mock: MockPump, _ model: AppModel, _ work: @escaping @MainActor () async -> T) async -> T?
    {
        var result: T?
        Task { @MainActor in result = await work() }
        for _ in 0..<120 where result == nil { await mock.run(model, for: 1) }
        return result
    }

    /// Another Mobi's backup, with its own profiles, limits and alerts.
    private func backup() async -> BackupContents? {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) {
            $0.pump.profiles = [
                ScriptedProfile(
                    segments: [
                        .init(startMinute: 0, basalMilliunitsPerHour: 700),
                        .init(startMinute: 360, basalMilliunitsPerHour: 1100)
                    ])
            ]
            $0.pump.maxBolusSettingMilliunits = 12_000
            $0.pump.lowInsulinAlertUnits = 30
            $0.pump.autoOffEnabled = true
            $0.pump.cgmHighAlert = (true, 240, 60)
        }
        await mock.run(model, for: 30)
        model.settings.garminBolusEnabled = true
        model.settings.remoteBolusLimitUnits = 5
        model.settings.showStats = true
        return await driving(mock, model) { await model.makeBackup() }
    }

    @Test func backupPage() async {
        let off = await SnapshotFixture.model(profile: .mobi())
        check("off", NavigationStack { BackupView(model: off) })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snap-backups")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let on = await SnapshotFixture.model(profile: .mobi())
        #expect(on.automaticBackup.turnOn(key: nil, folder: folder))
        check("on", NavigationStack { BackupView(model: on) })
        check("setUp", AutomaticBackupSheet(model: off) {}, height: 844)
    }

    @Test func restoreFromABackup() async throws {
        let contents = try #require(await backup())
        let model = await SnapshotFixture.model(paired: false)
        let review = await model.review(contents.app)
        check("review", RestoreBackupSheet(model: model, contents: contents, review: review))
        check("save", SaveBackupSheet(model: model, contents: contents), height: 844)
    }

    @Test func comparedWithThePump() async throws {
        let contents = try #require(await backup())
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi())
        await mock.run(model, for: 30)
        model.keepForPump(contents)
        let comparison = try #require(await driving(mock, model) { await model.comparePump() } ?? nil)
        check("groups", NavigationStack { PumpRestoreView(model: model, comparison: comparison) }, height: 1500)
        for group in [PumpRestore.Group.profile("Weekday"), .lowInsulin] {
            check(
                group == .lowInsulin ? "lowInsulin" : "profile",
                NavigationStack {
                    PumpRestoreGroupView(model: model, group: group, comparison: .constant(comparison))
                })
        }
    }
}
