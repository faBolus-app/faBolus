import Foundation
import PumpScript
import PumpSession
import Testing
import faBolusCore

@testable import PhoneApp

/// Keeping the pump's whole log, through the app.
@MainActor
@Suite struct PumpLogTests {
    /// A launched app whose pump has 12 readings the phone already holds.
    private func synced() async -> (Phone, AppModel) {
        let phone = Phone()
        addGlucoseHistory(phone.mock.pump, count: 12)
        let model = await phone.launch()
        #expect(await phone.until(model) { model.lastHistorySyncedAt != nil })
        return (phone, model)
    }

    @Test func turningItOnReadsWhatWasAlreadyHeldAndGoesOn() async throws {
        let (phone, model) = await synced()
        #expect(!model.settings.keepsPumpLog)
        #expect(await model.pumpLogSummary().records == 0)
        #expect(await model.setKeepsPumpLog(true) == nil)
        #expect(await model.isReadingPumpLog())
        await phone.mock.syncHistory(model)
        await phone.run(model, for: 10)
        #expect(await !model.isReadingPumpLog())
        let whole = await model.pumpLogSummary().records
        #expect(whole >= 12)
        let glucose = model.historyStore?.glucoseCount()

        _ = phone.mock.pump.appendHistory(
            typeId: 4000, at: phone.mock.pump.wallClockAtStart + UInt32(phone.mock.clock.elapsed), body: [])
        await phone.mock.syncHistory(model)
        #expect(await model.pumpLogSummary().records == whole + 1)
        // A record faBolus makes nothing of leaves the rest of the history as it was.
        #expect(model.historyStore?.glucoseCount() == glucose)

        #expect(await model.setKeepsPumpLog(false) == nil)
        _ = phone.mock.pump.appendHistory(
            typeId: 4001, at: phone.mock.pump.wallClockAtStart + UInt32(phone.mock.clock.elapsed), body: [])
        await phone.mock.syncHistory(model)
        #expect(await model.pumpLogSummary().records == whole + 1)
        guard case .file(let url) = await model.exportPumpLog() else { throw CocoaError(.fileNoSuchFile) }
        #expect(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count == whole + 2)
        model.deletePumpExports()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await model.pumpLogRoughCount() >= whole + 1)

        #expect(await model.setKeepsPumpLog(true) == nil)
        #expect(await model.eraseHistory() == .erased)
        #expect(await model.pumpLogSummary().records == 0)
        // Going on from here would leave a copy that looks whole.
        #expect(!model.settings.keepsPumpLog)
        #expect(await !model.isReadingPumpLog())
    }

    /// The history goes on, and the page says so and offers to read the log again.
    @Test func aRecordThatCannotBeKeptHoldsNothingBack() async throws {
        let (phone, model) = await synced()
        // A file where its folder should be.
        let folder = phone.directory.appendingPathComponent(AppModel.pumpLogFolder)
        try Data().write(to: folder)
        #expect(await model.setKeepsPumpLog(true) == nil)
        let before = model.lastHistorySyncedAt
        await phone.run(model, for: 5)
        await phone.mock.syncHistory(model)
        await phone.run(model, for: 10)
        #expect(model.settings.pumpLogHasGap)
        #expect(try #require(model.lastHistorySyncedAt) > (before ?? .distantPast))
        try FileManager.default.removeItem(at: folder)
        #expect(await model.readPumpLogAgain() == nil)
        await phone.mock.syncHistory(model)
        await phone.run(model, for: 10)
        #expect(await model.pumpLogSummary().records >= 12 && !model.settings.pumpLogHasGap)
    }
}
