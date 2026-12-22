import AppKit
import MacContent
import PeerLink
import RemoteClient
import RemoteProtocol
import SwiftUI
import Testing

/// Every screen of the Mac app, drawn in the states that change what it says.
@Suite @MainActor struct ScreenTests {
    private static let panel = CGSize(width: 340, height: 420)
    private static let settings = CGSize(width: 520, height: 520)

    private func alert(_ id: String, _ title: String, _ severity: SeverityToken, _ actions: [AlertActionToken] = [])
        -> AlertItem
    {
        AlertItem(
            id: id, title: title, body: "What it is, and what to do about it.", severity: severity, intent: .alert,
            dismissable: actions.isEmpty, actions: actions)
    }

    @Test func now() {
        let empty = Rig()
        draw(PanelView(model: empty.model), "now-unpaired", size: Self.panel)

        let rig = Rig()
        rig.hear()
        #expect(rig.model.menuBar.text == "142 ↗")
        #expect(rig.model.linkText == "No iPhone paired", "the fake link has no pairing")
        draw(PanelView(model: rig.model), "now-current", size: Self.panel)
        #expect(!rig.model.client.canCancel)

        rig.hear(mgdl: 262, trend: .upUp, age: 9 * 60)
        #expect(rig.model.menuBar.text == "262 · 9 min")
        draw(PanelView(model: rig.model), "now-old", size: Self.panel)
    }

    /// A bolus from anywhere is shown with its Cancel, and the cancel goes at once.
    @Test func aBolusGoing() throws {
        let rig = Rig()
        rig.hear(active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 20))
        #expect(rig.model.menuBar.delivering)
        let line = try #require(BolusWords.line(rig.model.client))
        #expect(line.text == "Delivering 3.50 U")
        #expect(line.tone == .going)
        draw(PanelView(model: rig.model), "now-delivering", size: Self.panel)
        rig.model.client.cancelBolus()
        #expect(BolusWords.cancelNote(rig.model.client) == "Cancelling")
        #expect(rig.link.sent.contains { if case .cancel = $0 { true } else { false } })
        draw(PanelView(model: rig.model), "now-cancelling", size: Self.panel)
        // The connection goes with the cancel on its way: it may not have arrived, and the user is told what to do.
        rig.link.connect(false)
        #expect(
            BolusWords.cancelNote(rig.model.client) == "The cancel may not have arrived. Stop it on the pump."
                || rig.model.client.contact.isLive(now: rig.model.client.now))
    }

    /// With the iPhone gone, nothing it said last is shown as going on now.
    @Test func theIPhoneLeavesDuringABolus() {
        let rig = Rig()
        rig.hear(active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 20))
        #expect(BolusWords.link(rig.model.client, paired: true, bluetoothProblem: nil) == "Pump connected")
        rig.link.connect(false)
        #expect(!rig.model.menuBar.delivering)
        #expect(rig.model.menuBar.phoneMissing)
        #expect(BolusWords.link(rig.model.client, paired: true, bluetoothProblem: nil) == "iPhone not connected")
        // Back in range, and faBolus has said nothing yet.
        #expect(rig.model.client.canCancel, "a cancel is still offered")
        draw(PanelView(model: rig.model), "now-gone", size: Self.panel)
    }

    /// The readings come with the connection, so a change shows without the panel ever opened.
    @Test func theHistoryIsAskedForOnConnecting() {
        let rig = Rig()
        rig.link.connect(true)
        #expect(rig.link.sent.contains { if case .poll(let poll) = $0 { poll.wantsHistory } else { false } })
    }

    @Test func alerts() {
        let rig = Rig()
        rig.model.tab = .alerts
        rig.hear()
        draw(PanelView(model: rig.model), "alerts-none", size: Self.panel)
        rig.hear(alerts: [
            alert("a", "Urgent low", .critical, [.acknowledge]), alert("b", "Cartridge low", .warning),
            alert("c", "Missed meal?", .info, [.dismiss])
        ])
        draw(PanelView(model: rig.model), "alerts", size: Self.panel)
        rig.model.settings.menuBar = [.glucose, .alerts]
        #expect(rig.model.menuBar.text == "142 ⚠︎ 3")
    }

    @Test func chart() {
        let rig = Rig()
        rig.model.tab = .chart
        rig.hear()
        rig.history(hours: 12)
        for hours in MacSettings.chartHourOptions {
            rig.model.settings.chartHours = hours
            draw(PanelView(model: rig.model), "chart-\(hours)h", size: Self.panel)
        }
        draw(
            PanelView(
                model: {
                    let m = Rig().model
                    m.tab = .chart
                    return m
                }()), "chart-none", size: Self.panel)
    }

    @Test func details() {
        let rig = Rig()
        rig.model.tab = .details
        rig.hear()
        draw(PanelView(model: rig.model), "details", size: Self.panel)
        rig.hear(age: 20 * 60)
        draw(PanelView(model: rig.model), "details-old", size: Self.panel)
        rig.model.settings.details = []
        draw(PanelView(model: rig.model), "details-empty", size: Self.panel)
    }

    @Test func settings() {
        let rig = Rig()
        rig.hear()
        for page in SettingsPage.allCases {
            draw(SettingsView(model: rig.model, page: page), "settings-\(page)", size: Self.settings)
        }
    }

    @Test func pairing() {
        let steps: [(String, PairingProgress)] = [
            ("looking", .looking), ("compare", .compare(code: "123456", peerName: "“My iPhone”")),
            ("waiting", .waitingForOther(code: "123456")),
            ("failed", .failed("The iPhone went out of range. Pair again on both."))
        ]
        for (name, progress) in steps {
            draw(
                PairingSteps(progress: progress, problem: nil, accept: {}, again: {}, cancel: {}).padding(20),
                "pairing-\(name)", size: CGSize(width: 480, height: 260))
        }
    }

    /// The menu bar's own drawing: an old reading has no color of its range, on or off.
    @Test func theMenuBarTitle() throws {
        func color(_ title: NSAttributedString) -> NSColor? {
            title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        }
        let rig = Rig()
        rig.hear()
        let current = rig.model.menuBar
        #expect(color(StatusItemController.title(current, colors: true)) != nil)
        #expect(color(StatusItemController.title(current, colors: false)) == nil)
        rig.hear(age: 9 * 60)
        #expect(color(StatusItemController.title(rig.model.menuBar, colors: true)) == .secondaryLabelColor)
    }
}

@Suite @MainActor struct MacSettingsTests {
    @Test func choicesAreKept() {
        let defaults = Rig.defaults()
        let settings = MacSettings(defaults: defaults)
        #expect(settings.menuBar == MenuBarValue.defaults)
        #expect(settings.notifiesAlerts, "on until the user turns it off")
        settings.menuBar = [.iob, .glucose]
        settings.details = []
        settings.chartHours = 12
        settings.notifiesAlerts = false
        settings.colorsGlucose = false
        let again = MacSettings(defaults: defaults)
        #expect(again.menuBar == [.iob, .glucose])
        #expect(again.details.isEmpty, "an emptied list stays empty")
        #expect(again.chartHours == 12)
        #expect(!again.notifiesAlerts)
        #expect(!again.colorsGlucose)
    }

    /// Another iPhone was paired: nothing the last one said is shown as this one's.
    @Test func forgettingThePhoneClearsWhatItSaid() {
        let rig = Rig()
        rig.hear(active: ActiveBolus(requestedMilliunits: 1000, deliveredMilliunits: nil, startedAt: Rig.now - 5))
        rig.history(hours: 3)
        rig.model.client.forgetPhone()
        #expect(rig.model.menuBar.text == "--")
        #expect(rig.model.client.readings.isEmpty)
        #expect(!rig.model.client.canCancel)
        #expect(!rig.model.client.contact.connected)
    }
}
