import PumpScript
import SwiftUI
import Testing
import UIKit
import faBolusCore

@testable import PhoneApp
@testable import faBolus

/// The cartridge steps on screen while the connection goes and comes back: the page ends up where the pump is, and no
/// step is sent again.
@MainActor @Suite(.serialized) struct CartridgeConnectionTests {
    private final class Steps { var seen: [CartridgeStepsView.Step] = [] }

    /// Opens the page at `start`, loses the pump, changes it with `away`, and brings it back; `back` runs then. `losing`
    /// loses it and brings it back in its own way instead. Returns the steps the page went to.
    private func steps(
        from start: CartridgeStepsView.Step, away: (MockPump) -> Void, back: (MockPump) -> Void = { _ in },
        losing: ((AppModel) async -> Void)? = nil, turns: Int = 40
    ) async -> [CartridgeStepsView.Step] {
        let (model, mock) = await SnapshotFixture.modelAndPump(profile: .mobi()) { $0.pump.suspended = true }
        mock.pump.alertBitmap = 0
        let steps = Steps()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window.windowScene = scene
        }
        window.rootViewController = UIHostingController(
            rootView: NavigationStack {
                CartridgeStepsView(
                    model: model, flow: .whole, start: start, quietSeconds: 1, onStep: { steps.seen.append($0) }
                ) { _ in }
            })
        window.makeKeyAndVisible()
        func turn(_ n: Int) async {
            for _ in 0..<n {
                await mock.run(model, for: 1)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        await turn(3)
        if let losing {
            away(mock)
            await losing(model)
        } else {
            mock.transport.pumpWalksAway()
            for _ in 0..<60 where model.pump.link == .connected { await turn(1) }
            #expect(model.pump.link != .connected)
            away(mock)
            await turn(2)
            #expect(steps.seen.isEmpty, "nothing moves while the pump is gone")
            mock.transport.pumpComesBack()
        }
        for _ in 0..<120 where model.pump.link != .connected { await turn(1) }
        #expect(model.pump.link == .connected)
        // The link shows as connected a moment before the session takes the pump's reports.
        await turn(3)
        back(mock)
        for _ in 0..<turns where steps.seen.isEmpty { await turn(3) }
        await turn(10)
        // The cartridge steps' own commands (a change, a load, a tubing fill's start and end, a cannula fill) are all
        // signed; a status read shares one's number.
        #expect(!mock.pump.arrivals.contains { $0.signedTime != nil && (144...152).contains($0.opCode) })
        window.isHidden = true
        await model.shutdown()
        return steps.seen
    }

    @Test func aFillLetGoWhileAwayAsksAboutDrops() async {
        let seen = await steps(from: .filling) { $0.pump.fillTubingStatus = 0 }
        #expect(seen == [.fillingStopped])
    }

    /// Gone and back before the page is drawn again, as with the phone locked: the pump is asked all the same. Its
    /// report of the button let go was missed, and the step has no button to go on with.
    @Test func aConnectionBackBeforeThePageIsDrawnIsNoticed() async {
        let seen = await steps(
            from: .filling, away: { $0.pump.fillTubingStatus = 0 },
            losing: { model in
                await model.handle(.linkChanged(.disconnected))
                await model.handle(.disconnected(.linkLost(code: 6)))
                await model.handle(.linkChanged(.connected))
            })
        #expect(seen == [.fillingStopped])
    }

    /// Still held when the pump is back: letting go moves the page on, and nothing puts it back.
    @Test func aFillStillHeldGoesOnWhenLetGo() async {
        let seen = await steps(from: .filling, away: { $0.pump.fillTubingStatus = 1 }) { mock in
            mock.pump.fillTubingStatus = 0
            mock.pump.holdPumpButton(false)
        }
        #expect(seen == [.fillingStopped])
    }

    /// The new cartridge's own report is believed before the pump's state is.
    @Test func aCartridgeFoundAfterTheConnectionIsBackIsHeard() async {
        let seen = await steps(from: .detecting, away: { _ in }) { $0.pump.reportCartridgeDetected(percent: 100) }
        #expect(seen == [.changed])
    }

    /// The pump doesn't say where it is: the page stays and offers to ask again.
    @Test func aPumpThatDoesNotSayMovesNothing() async {
        #expect(await steps(from: .detecting, away: { _ in }, turns: 25).isEmpty)
        #expect(await steps(from: .cannulaFilling, away: { _ in }, turns: 5).isEmpty)
    }
}
