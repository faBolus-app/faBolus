#if DEBUG
import Foundation
import PhoneApp

/// The practice pump: a scripted t:slim X2 or Mobi under the real session, for the simulator and for trying screens
/// without a pump. Debug builds only; turned on from the Debug menu or with the `-mockPump YES` launch argument, and
/// read at launch. `-mockPumpModel mobi` makes it a Mobi, and `-mockScenario lows` starts it in a scenario.
@MainActor
enum DebugMock {
    static let key = "mockPump"
    static let modelKey = "mockPumpModel"
    static let scenarioKey = "mockScenario"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    static let model =
        UserDefaults.standard.string(forKey: modelKey).flatMap(MockPump.PracticeModel.init(rawValue:)) ?? .tslim
    static let pump = MockPump(practising: model)

    /// Each practice pump's own files, apart from the other's and from a real pump's.
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(
            model == .mobi ? "mock-pump-mobi" : "mock-pump", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The scenario asked for at launch, once the pump has had time to connect.
    static func runLaunchScenario() {
        guard
            let scenario = UserDefaults.standard.string(forKey: scenarioKey)
                .flatMap(MockPump.Scenario.init(rawValue:))
        else { return }
        Task {
            try? await Task.sleep(for: .seconds(12))
            pump.run(scenario)
        }
    }
}
#endif
