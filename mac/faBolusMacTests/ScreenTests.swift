import AppKit
import MacContent
import PeerLink
import RemoteClient
import RemoteProtocol
import SwiftUI
import Testing

/// Every screen of the Mac app, drawn in the states that change what it says.
@Suite @MainActor struct ScreenTests {
    private static let panel = PanelView.size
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

    private func shows(_ rig: Rig, _ name: String) { draw(PanelView(model: rig.model), name, size: Self.panel) }

    /// The whole way to a carb bolus: entry, question, confirm, and what was sent is what was shown.
    @Test func aBolus() throws {
        let rig = Rig(paired: true)
        rig.hear(mgdl: 190, bolus: true)
        let client = rig.model.client
        #expect(client.startBlock == nil)
        shows(rig, "bolus-ready")
        client.beginBolus()
        shows(rig, "bolus-entry")
        client.edit { $0.take("45", $1) }
        let question = try #require(client.draft?.question(client.facts))
        shows(rig, "bolus-question")
        client.edit { _ = $0.answer(question, yes: true, $1) }
        shows(rig, "bolus-answered")
        #expect(client.arm())
        let dose = try #require(client.armed)
        shows(rig, "bolus-confirm")
        #expect(rig.confirm())
        #expect(client.draft == nil, "the panel goes back to what the bolus is doing")
        shows(rig, "bolus-sending")
        let sent = try #require(
            rig.link.sent.compactMap { if case .bolus(let request) = $0 { request } else { nil } }.first)
        #expect(sent.amount == .calculator(carbsGrams: 45, estimateMilliunits: dose.milliunits))

        // The phone asks before it goes: Go on brings the same dose back to confirm again.
        rig.refuse(asking: [.lowInsulin])
        shows(rig, "bolus-asked")
        #expect(client.goOn())
        shows(rig, "bolus-confirm-again")
        #expect(client.armed?.milliunits == dose.milliunits)
    }

    /// Closing the panel drops a dose that wasn't sent.
    @Test func closingThePanelDropsTheDose() {
        let rig = Rig(paired: true)
        rig.hear(bolus: true)
        let client = rig.model.client
        client.panel(open: true)
        client.beginBolus()
        client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("1.5", facts)
        }
        #expect(client.arm())
        client.panel(open: false)
        #expect(client.armed == nil && client.draft == nil)
        #expect(!client.deliver())
    }

    @Test func aBolusThatCantStart() {
        let rig = Rig(paired: true)
        rig.hear()
        #expect(rig.model.client.startBlock == .off)
        shows(rig, "bolus-off")
        rig.hear(bolus: true)
        rig.model.client.beginBolus()
        // Another bolus starts from the phone meanwhile: this one is held, and that one can be cancelled here.
        rig.hear(
            active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 5),
            bolus: true, block: .bolusInProgress)
        #expect(!rig.model.client.arm())
        shows(rig, "bolus-entry-held")
    }

    /// The most the confirm screen ever says: an extended bolus with a correction, gone on from every question.
    @Test func anExtendedBolus() throws {
        let rig = Rig(paired: true)
        rig.hear(
            mgdl: 190, noPumpScreen: true, bolus: true,
            offer: ExtendedBolusOffer(longestSeconds: 8 * 3600, stepMilliunits: 50))
        let client = rig.model.client
        client.beginBolus()
        client.edit { $0.take("60", $1) }
        let question = try #require(client.draft?.question(client.facts))
        client.edit { _ = $0.answer(question, yes: true, $1) }
        #expect(client.arm())
        let choices = try #require(client.armed).extendChoices(client.facts)
        let first = try #require(ExtendView.first(choices))
        #expect(first.nowPercent == 50 && first.duration == 7200)
        #expect(client.extend(first))
        shows(rig, "bolus-extended")
        #expect(rig.confirm())
        rig.refuse(asking: [.lowInsulin, .maxHourlyBolus, .tooManyBoluses])
        #expect(client.goOn())
        #expect(client.armed?.extended != nil)
        shows(rig, "bolus-extended-again")
    }

    /// The last bolus may have gone in: said on the way to another, wherever that is started from.
    @Test func anUnresolvedBolusIsSaidBeforeTheNext() throws {
        let rig = Rig(paired: true)
        rig.hear(bolus: true)
        let client = rig.model.client
        client.beginBolus()
        client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("4", facts)
        }
        #expect(client.arm() && rig.confirm())
        rig.link.say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: try #require(client.sent?.id), outcome: .unknown, requestedMilliunits: 4000,
                    deliveredMilliunits: nil, message: "The outcome isn't known. Check the pump.", sentAt: Rig.now)))
        #expect(client.sent?.isUnresolved == true)
        client.beginBolus()
        #expect(client.draft != nil)
        shows(rig, "bolus-entry-unresolved")
    }

    /// A suggestion from an alert opens the entry, filled in and not confirmed.
    @Test func aBolusFromAMissedMeal() {
        let rig = Rig(paired: true)
        let meal = AlertItem(
            id: "m", title: "Possible missed meal", body: "Glucose is rising as after a meal.", severity: .warning,
            intent: .alert, dismissable: false, actions: [.bolus, .dismiss], prefillCarbs: 40)
        rig.model.tab = .alerts
        rig.hear(alerts: [meal])
        shows(rig, "alerts-meal-off")
        rig.hear(alerts: [meal], bolus: true)
        shows(rig, "alerts-meal")
        rig.model.client.answer(meal, .bolus)
        #expect(rig.model.client.draft?.carbsGrams == 40)
        #expect(rig.model.client.armed == nil)
    }

    @Test func anUnknownOutcome() throws {
        let rig = Rig(paired: true)
        rig.hear(noPumpScreen: true, bolus: true, block: .outcomeUnknown, reviewable: true)
        let client = rig.model.client
        #expect(client.reviewOffered)
        shows(rig, "review-offered")
        // The most the Now screen has to say, on a pump with no screen of its own.
        let longest = Rig(paired: true)
        longest.hear(noPumpScreen: true, bolus: true)
        longest.model.client.beginBolus()
        longest.model.client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("4", facts)
        }
        #expect(longest.model.client.arm() && longest.confirm())
        longest.link.say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: try #require(longest.model.client.sent?.id), outcome: .unknown,
                    requestedMilliunits: 4000, deliveredMilliunits: nil,
                    message:
                        "The connection to the pump dropped while this bolus was starting, so how much was delivered isn't known. Review it before you bolus again.",
                    sentAt: Rig.now)))
        longest.hear(noPumpScreen: true, bolus: true, block: .outcomeUnknown, reviewable: true)
        shows(longest, "now-longest")
        client.beginReview()
        shows(rig, "review-reading")
        let id = try #require(
            rig.link.sent.compactMap { if case .reviewUnknown(let ask) = $0 { ask.requestId } else { nil } }.first)
        rig.link.say(
            .unknownReview(
                UnknownReviewPayload(
                    requestId: id,
                    answer: .review(
                        .init(
                            readAt: Rig.now, outcomes: [.init(requestedMilliunits: 2500, at: Rig.now - 600)],
                            lastBolus: .init(
                                requestedMilliunits: 2500, deliveredMilliunits: 1200, at: Rig.now - 620),
                            insulinOnBoardMilliunits: 1900)),
                    sentAt: Rig.now)))
        shows(rig, "review")
        // Closed and opened again, the panel is back at the glucose.
        client.panel(open: false)
        #expect(client.review == nil)
        // The most the phone lists, two of them alike.
        client.beginReview()
        let next = try #require(
            rig.link.sent.compactMap { if case .reviewUnknown(let ask) = $0 { ask.requestId } else { nil } }.last)
        rig.link.say(
            .unknownReview(
                UnknownReviewPayload(
                    requestId: next,
                    answer: .review(
                        .init(
                            readAt: Rig.now,
                            outcomes: (0..<WireLimits.maxReviewOutcomes).map {
                                .init(requestedMilliunits: 1000, at: Rig.now - 7200 - $0)
                            }, lastBolus: nil, insulinOnBoardMilliunits: 1900)), sentAt: Rig.now)))
        shows(rig, "review-many")
        client.endReview()
        // On a pump with its own screen it is checked there, not here.
        rig.hear(bolus: true, block: .outcomeUnknown)
        #expect(!client.reviewOffered)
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

/// Where the panel opens: whole, under the menu bar, whatever the item says about where it is.
@Suite @MainActor struct PanelPlaceTests {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let visible = NSRect(x: 0, y: 70, width: 1440, height: 797)

    private func place(_ item: NSRect?, _ screen: NSRect? = nil, _ visible: NSRect? = nil) -> NSRect {
        PanelWindow.frame(
            size: PanelView.size, item: item, screen: screen ?? self.screen, visible: visible ?? self.visible)
    }

    @Test func itHangsUnderItsItem() {
        let frame = place(NSRect(x: 900, y: 870, width: 60, height: 24))
        #expect(frame.midX == 930)
        #expect(frame.maxY < visible.maxY && frame.maxY > visible.maxY - 20)
        #expect(frame.size == PanelView.size)
    }

    @Test func itIsNeverOffTheScreen() {
        let second = NSRect(x: -1920, y: 200, width: 1920, height: 1080)
        let items: [(NSRect?, NSRect, NSRect)] = [
            (nil, screen, visible), (NSRect(x: 0, y: 0, width: 40, height: 24), screen, visible),
            (NSRect(x: 1430, y: 870, width: 60, height: 24), screen, visible),
            (NSRect(x: 2, y: 870, width: 20, height: 24), screen, visible),
            (NSRect(x: 5000, y: 5000, width: 20, height: 24), screen, visible),
            (NSRect(x: -30, y: 1250, width: 20, height: 24), second, second.insetBy(dx: 0, dy: 15))
        ]
        for (item, screen, visible) in items {
            #expect(visible.contains(place(item, screen, visible)), "\(String(describing: item))")
        }
    }
}

@Suite @MainActor struct SettingsWindowTests {
    /// Each page has the one size and its own title, so the window neither moves nor grows between them.
    @Test func everyPageIsOneSize() {
        let tabs = SettingsWindow.pages(Rig().model)
        #expect(tabs.map(\.title) == SettingsPage.allCases.map(\.rawValue))
        for page in tabs { #expect(page.preferredContentSize == SettingsView.size) }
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
