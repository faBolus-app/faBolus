import PhoneApp
import PumpScript
import SwiftUI
import Testing
import UIKit

@testable import faBolus

/// The full-screen messages of a pump with no screen of its own, presented by the app's root view.
@MainActor
@Suite(.serialized) struct PumpMessageCoverTests {
    /// Waits up to 10 s for `condition`, letting UIKit's presentations run.
    private func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// An alarm waiting behind a malfunction's message comes up once that message is closed, and goes once it is
    /// acknowledged.
    @Test func closingAMalfunctionBringsUpTheAlarmBehindIt() async throws {
        let model = await SnapshotFixture.model(profile: .mobi()) { mock in
            mock.pump.alertBitmap = 0
            mock.pump.alarmBitmap = 1 << 3
            mock.pump.malfunctionBitmap = 1 << 9
        }
        let malfunction = try #require(model.malfunctionScreen)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIHostingController(rootView: RootView(model: model))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        /// The cover, once its presentation has finished.
        func cover() -> UIViewController? {
            guard let shown = root.presentedViewController, !shown.isBeingPresented, !shown.isBeingDismissed else {
                return nil
            }
            return shown
        }
        #expect(await until { cover() != nil })

        Task { await model.closeMalfunctionScreen(malfunction) }
        #expect(await until { model.malfunctionScreen == nil })
        let alarm = try #require(model.alarmScreen)
        // Once the malfunction's cover has gone, the alarm's is up.
        try await Task.sleep(for: .seconds(2))
        #expect(await until { cover() != nil })

        Task { await model.acknowledgeAlarmScreen(alarm) }
        #expect(await until { model.alarmScreen == nil })
        #expect(await until { root.presentedViewController == nil })
    }
}
