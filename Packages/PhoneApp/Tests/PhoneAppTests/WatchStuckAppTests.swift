import Alerts
import RemoteProtocol
import Testing
import WatchLink

@testable import PhoneApp

/// Garmin's SDK stops completing sends while the watch's polls still arrive: the app says so, on the phone and in
/// Settings, and opening it again takes that back.
@MainActor
@Suite struct WatchStuckAppTests {
    private var poll: RemoteMessage {
        .poll(
            PollPayload(
                configRevision: nil, awaitingRequestId: nil, wantsHistory: false, freshGlucose: false,
                appVersion: "0.1.0"))
    }

    @Test func aStuckWatchLinkIsToldUntilTheAppIsOpenedAgain() async {
        let phone = Phone()
        let clock = StoppedClock()
        let model = await phone.launch(adjust: { $0.watchClock = clock })
        #expect(!model.alertSwitches.contains(.watchStuck), "no watch chosen")
        phone.watch.connect()
        await phone.settle(model)
        #expect(model.alertSwitches.contains(.watchStuck))
        phone.watch.completesSends = false
        for _ in 0..<8 {
            clock.now += 100
            phone.watch.receive(poll)
            await phone.settle(model)
        }
        #expect(model.watch?.sendsStuck == true)
        #expect(model.watch?.settingsText == "Stuck. Close faBolus and open it again.")
        #expect(await phone.notifications.added.filter { $0.identifier == AlertEngine.watchStuckId }.count == 1)
        // The watch isn't told: it could only hear it once that's over.
        let titles = phone.watch.sent.flatMap {
            if case .status(let s) = $0 { s.alerts.map(\.title) } else { [String]() }
        }
        #expect(!titles.contains(AlertEngine.watchStuckTitle))
        #expect(await model.diagnostics().contains("Sends stuck: true"))
        await model.shutdown()

        phone.watch.completesSends = true
        let next = await phone.launch()
        #expect(await phone.notifications.removed.contains(AlertEngine.watchStuckId))
        #expect(next.watch?.sendsStuck == false)
        // The restart cleared it, and the export still tells of it.
        let export = await next.diagnostics()
        #expect(export.contains("Sends stuck: false"))
        let earlier = export.components(separatedBy: "## Earlier runs of the app").last ?? ""
        #expect(earlier.contains("STUCK "))
        #expect(earlier.contains("to the end of the run"))
        #expect(earlier.contains("Sends stuck: true"))
        await next.shutdown()
    }
}
