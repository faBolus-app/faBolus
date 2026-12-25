import Foundation
import PumpScript
import Testing
import faBolusCore

@testable import PhoneApp

/// The practice pump connects as the model asked for, and does what its scenarios say.
@MainActor struct PracticePumpTests {
    private func launch(_ practice: MockPump.PracticeModel) async -> (MockPump, AppModel) {
        let mock = MockPump(practising: practice)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var env = mock.environment(
            directory: directory, settings: UserDefaults(suiteName: UUID().uuidString)!, paired: true)
        env.historyInMemory = true
        let model = AppModel(environment: env)
        await model.launch(appActive: true)
        await mock.run(model, for: 15)
        return (mock, model)
    }

    @Test(arguments: MockPump.PracticeModel.allCases)
    func itConnectsAsItsModel(practice: MockPump.PracticeModel) async {
        let (_, model) = await launch(practice)
        #expect(model.pump.link == .connected)
        #expect(model.pairing?.model == (practice == .mobi ? .mobi : .tslimX2))
        #expect(model.showsPumpStateCard == (practice == .mobi))
        await model.shutdown()
    }

    /// The chart shows every color and both its edges: an urgent low, and a high past the default top of 300.
    @Test(arguments: MockPump.PracticeModel.allCases)
    func itsReadingsRunFromAnUrgentLowToPastTheTop(practice: MockPump.PracticeModel) async {
        let (mock, model) = await launch(practice)
        await mock.run(model, for: 60)
        let readings = model.glucoseHistory.map(\.mgdl)
        #expect(readings.contains { $0 < 54 } && readings.contains { $0 > 300 })
        await model.shutdown()
    }

    @Test func aLowRaisesThreeAlertsAndClears() async {
        let (mock, model) = await launch(.mobi)
        mock.run(.lows)
        await mock.run(model, for: 15)
        #expect(model.pump.alerts?.value.count == 3)
        mock.run(.clear)
        await mock.run(model, for: 15)
        #expect(model.pump.alerts?.value.isEmpty == true)
        await model.shutdown()
    }

    @Test func itGoesOutOfReachAndComesBack() async {
        let (mock, model) = await launch(.mobi)
        mock.run(.outOfReach)
        await mock.run(model, for: 5)
        #expect(model.pump.link != .connected)
        mock.run(.backInReach)
        await mock.run(model, for: 60)
        #expect(model.pump.link == .connected)
        await model.shutdown()
    }
}
