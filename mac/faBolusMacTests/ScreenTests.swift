import AppKit
import MacContent
import PeerLink
import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI
import Testing

/// Every screen of the Mac app, drawn in the states that change what it says.
@Suite @MainActor struct ScreenTests {
    private static let panel = PanelView.size
    private static let settings = CGSize(width: 520, height: 520)

    private func alert(
        _ id: String, _ title: String, _ severity: SeverityToken, _ actions: [AlertActionToken] = [],
        body: String = "What it is, and what to do about it."
    ) -> AlertItem {
        AlertItem(
            id: id, title: title, body: body, severity: severity, intent: .alert,
            dismissable: actions.isEmpty, actions: actions)
    }

    @Test func now() {
        let empty = Rig()
        shows(empty, "now-unpaired")

        let rig = Rig()
        rig.hear()
        #expect(rig.model.menuBar.text == "142 ↗")
        #expect(rig.model.linkText == "No iPhone paired", "the fake link has no pairing")
        shows(rig, "now-current")
        #expect(!rig.model.client.canCancel)

        rig.hear(mgdl: 262, trend: .upUp, age: 9 * 60)
        #expect(rig.model.menuBar.text == "262 · 9 min")
        shows(rig, "now-old")
    }

    /// A bolus from anywhere is shown with its Cancel, and the cancel goes at once.
    @Test func aBolusGoing() throws {
        let rig = Rig()
        rig.hear(active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 20))
        // Nothing was sent from this Mac: the bolus is the phone's word, as for one begun on the pump or a watch.
        #expect(!rig.link.sent.contains { if case .bolus = $0 { true } else { false } })
        #expect(rig.model.menuBar.bolus == .going(milliunits: 3500, isCurrent: true))
        #expect(StatusItemController.title(rig.model.menuBar, colors: true).string == "3.50 U 142 ↗")
        #expect(StatusItemController.mark(rig.model.menuBar) != nil)
        // A click leads to its Cancel, whatever tab was open last.
        rig.model.tab = .chart
        rig.model.turnToWhatMatters()
        #expect(rig.model.tab == .now)
        let line = try #require(BolusWords.line(rig.model.client))
        #expect(line.text == "Delivering 3.50 U")
        #expect(line.tone == .going)
        shows(rig, "now-delivering")
        rig.model.client.cancelBolus()
        #expect(BolusWords.cancelNote(rig.model.client) == "Cancelling" && BolusWords.isCancelling(rig.model.client))
        #expect(rig.link.sent.contains { if case .cancel = $0 { true } else { false } })
        shows(rig, "now-cancelling")
        // The connection goes with the cancel on its way: it may not have arrived, and the user is told what to do.
        rig.link.connect(false)
        #expect(
            BolusWords.cancelNote(rig.model.client) == "The cancel may not have arrived. Stop it on the pump."
                || rig.model.client.contact.isLive(now: rig.model.client.now))
    }

    /// The panel as it is and as the slim one.
    private func shows(_ rig: Rig, _ name: String) {
        draw(PanelView(model: rig.model), name, size: Self.panel)
        rig.model.settings.isSlim = true
        #expect(PanelView.size(for: rig.model) == SlimView.size, "one size, whatever it shows")
        draw(PanelView(model: rig.model), "slim-\(name)", size: SlimView.size)
        rig.model.settings.isSlim = false
    }

    private func drawSlim(_ view: some View, _ name: String) {
        draw(SlimView.card { view }, name, size: SlimView.size)
    }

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
        drawSlim(SlimQuestion(client: client, question: question) {}, "slim-bolus-question-asked")
        client.edit { _ = $0.answer(question, yes: true, $1) }
        shows(rig, "bolus-answered")
        #expect(client.arm())
        let dose = try #require(client.armed)
        shows(rig, "bolus-confirm")
        #expect(rig.confirm())
        #expect(client.draft == nil, "the panel goes back to what the bolus is doing")
        shows(rig, "bolus-sending")
        if let id = client.sent?.id {
            rig.link.say(
                .bolusOutcome(
                    BolusOutcomePayload(
                        requestId: id, outcome: .received, requestedMilliunits: dose.milliunits,
                        deliveredMilliunits: nil, message: nil, sentAt: Rig.now)))
        }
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
        #expect(rig.model.menuBar.bolus == nil)
        #expect(rig.model.menuBar.phoneMissing)
        #expect(BolusWords.line(rig.model.client)?.text == "Was delivering 3.50 U")
        #expect(BolusWords.link(rig.model.client, paired: true, bluetoothProblem: nil) == "iPhone not connected")
        // Back in range, and faBolus has said nothing yet.
        #expect(rig.model.client.canCancel, "a cancel is still offered")
        shows(rig, "now-gone")
    }

    /// It ends as it began, by the phone's word; an unknown outcome is marked wherever the bolus was started.
    @Test func aBolusFromElsewhereEnds() {
        let rig = Rig(paired: true)
        rig.hear(
            active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 20),
            bolus: true, block: .bolusInProgress)
        #expect(rig.model.menuBar.mark == .bolus)
        rig.hear(bolus: true)
        #expect(rig.model.menuBar.mark == nil)
        rig.model.tab = .chart
        rig.model.turnToWhatMatters()
        #expect(rig.model.tab == .chart, "with nothing marked, the last tab")
        rig.hear(bolus: true, block: .outcomeUnknown)
        #expect(rig.model.menuBar.bolus == .check("Check the last bolus on the pump"))
    }

    /// A bolus the phone turned down is marked until the user has had the reason in front of them.
    @Test func aRefusalIsMarkedUntilSeen() throws {
        let rig = Rig(paired: true)
        rig.hear(bolus: true)
        let client = rig.model.client
        client.beginBolus()
        client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("4", facts)
        }
        #expect(client.arm() && rig.confirm())
        #expect(rig.model.menuBar.bolus == .going(milliunits: 4000, isCurrent: true))
        rig.model.panelChanged(open: false)
        rig.refuse(asking: [])
        #expect(rig.model.menuBar.mark == .checkBolus)
        rig.model.panelChanged(open: true)
        #expect(rig.model.menuBar.mark == nil)
    }

    /// Seeing it settles nothing when the bolus may have gone in. The phone does, whenever that is.
    @Test func anUnknownOutcomeStaysMarked() throws {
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
        rig.hear(bolus: true, block: .outcomeUnknown)
        rig.model.panelChanged(open: true)
        rig.model.panelChanged(open: false)
        #expect(rig.model.menuBar.bolus == .check("The outcome isn't known. Check the pump."))
        rig.hear(bolus: true)
        #expect(rig.model.menuBar.mark == nil, "settled there: the phone would take the next one")
        #expect(client.sent?.isUnresolved == true && !BolusWords.mayHaveGoneIn(client))
    }

    /// Any alert is on the first screen, with its buttons, beside whatever else that has to say.
    @Test func anAlertIsOnTheFirstScreen() throws {
        let low = alert("a", "Urgent low", .critical, [.acknowledge])
        let cartridge = alert("b", "Cartridge low", .warning)
        let rig = Rig(paired: true)
        rig.model.tab = .chart
        rig.hear(alerts: [cartridge, low], bolus: true)
        #expect(rig.model.menuBar.pieces.last?.tone == .alert(.critical))
        rig.model.turnToWhatMatters()
        #expect(rig.model.tab == .now)
        shows(rig, "now-alert")
        rig.hear(alerts: [alert("c", "Low insulin", .info)], bolus: true)
        rig.history(hours: 3)
        shows(rig, "now-alert-info")
        rig.hear(
            alerts: [cartridge],
            active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 20),
            bolus: true, block: .bolusInProgress)
        rig.model.client.cancelBolus()
        shows(rig, "now-alert-delivering")
        // The most there is to say, with an alert over it.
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
        longest.hear(alerts: [low], noPumpScreen: true, bolus: true, block: .outcomeUnknown, reviewable: true)
        shows(longest, "now-alert-longest")
        // A cancel that didn't go is said before the bolus's own words, which may be cut short.
        longest.link.takes = false
        longest.model.client.cancelBolus()
        shows(longest, "now-alert-longest-cancel")
    }

    /// Texts as long as the phone's own, with each thing that can be under them.
    @Test func aLongAlertLeavesRoomForTheButtons() {
        let long = alert(
            "a", "Cartridge removed", .warning, [.dismiss, .bolus],
            body: "The cartridge was taken out during delivery. Put it back or load a new one, then resume insulin.")
        let rig = Rig(paired: true)
        rig.hear(alerts: [long], bolus: true)
        shows(rig, "long-alert")
        rig.hear(alerts: [long])
        shows(rig, "long-alert-off")
        rig.hear(alerts: [long], bolus: true)
        let client = rig.model.client
        client.beginBolus()
        client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("4", facts)
        }
        #expect(client.arm() && rig.confirm())
        rig.refuse(asking: [.lowInsulin])
        shows(rig, "long-alert-asked")
        rig.link.connect(false)
        shows(rig, "long-alert-gone")
        // Cancel and a Bolus that can't be, together: the reason is there.
        let locked = Rig(paired: true)
        locked.hear(alerts: [long], noPumpScreen: true, bolus: true, block: .deliveryLocked)
        #expect(locked.model.client.canCancel)
        shows(locked, "long-alert-locked")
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
        shows(rig, "alerts-none")
        rig.hear(alerts: [
            alert("a", "Urgent low", .critical, [.acknowledge]), alert("b", "Cartridge low", .warning),
            alert("c", "Missed meal?", .info, [.dismiss])
        ])
        shows(rig, "alerts")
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
            shows(rig, "chart-\(hours)h")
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
        shows(rig, "details")
        rig.hear(age: 20 * 60)
        shows(rig, "details-old")
        rig.model.settings.details = []
        shows(rig, "details-empty")
    }

    /// The slim panel is one card of one size, with one screen at a time, as the iPhone's Live Activity.
    @Test func theSlimPanel() throws {
        let rig = Rig(paired: true)
        let model = rig.model
        #expect(PanelView.size(for: model) == PanelView.size, "until the user asks for it")
        model.settings.isSlim = true
        #expect(SlimView.size.height < PanelView.size.height / 2)
        // An alert is what it opens on, until the user has closed it.
        let low = alert("a", "Urgent low", .critical, [.acknowledge])
        rig.hear(alerts: [low, alert("b", "Low insulin", .info)], bolus: true)
        model.turnToWhatMatters()
        guard case .alerts = model.slimScreen else { return #expect(Bool(false), "the alert") }
        model.closeAlerts()
        model.turnToWhatMatters()
        guard case .home = model.slimScreen else { return #expect(Bool(false), "closed: the glucose") }
        // With a bolus going, its Cancel comes first.
        rig.hear(
            alerts: [alert("c", "Occlusion", .critical)],
            active: ActiveBolus(requestedMilliunits: 3500, deliveredMilliunits: nil, startedAt: Rig.now - 20),
            bolus: true, block: .bolusInProgress)
        model.turnToWhatMatters()
        guard case .home = model.slimScreen else { return #expect(Bool(false), "the bolus") }
    }

    /// A click of its own on Cancel always cancels, however soon; so does a double-click there on any other bolus.
    @Test func aCancelIsNeverTakenForADoubleClick() {
        func cancels(_ rig: Rig) -> Int {
            rig.link.sent.filter { if case .cancel = $0 { true } else { false } }.count
        }
        let rig = Rig(paired: true)
        rig.hear(bolus: true)
        let client = rig.model.client
        client.beginBolus()
        client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("4", facts)
        }
        #expect(client.arm() && rig.confirm())
        client.cancelBolus(clicks: 1)
        #expect(cancels(rig) == 1)
        client.cancelBolus(clicks: 2)
        #expect(cancels(rig) == 2, "with one asked for, the next is the user's too")
        let other = Rig(paired: true)
        other.hear(
            active: ActiveBolus(requestedMilliunits: 1000, deliveredMilliunits: nil, startedAt: Rig.now - 1),
            bolus: true, block: .bolusInProgress)
        other.model.client.cancelBolus(clicks: 2)
        #expect(cancels(other) == 1)
    }

    /// This Mac's bolus has a screen to itself. Closed while it goes, it is back with how it ended.
    @Test func theSlimPanelsOwnBolus() throws {
        let rig = Rig(paired: true)
        let model = rig.model
        model.settings.isSlim = true
        rig.hear(bolus: true)
        let client = model.client
        client.beginBolus()
        client.edit { draft, facts in
            draft.setMode(.units)
            draft.take("4", facts)
        }
        guard case .bolus = model.slimScreen else { return #expect(Bool(false), "the entry") }
        #expect(client.arm())
        #expect((1...ArmedDose.lifetimeSeconds).contains(client.confirmSecondsLeft))
        #expect(rig.confirm())
        guard case .result = model.slimScreen else { return #expect(Bool(false), "sending") }
        // The rest of a double-click on Confirm lands on Cancel, and isn't one.
        client.cancelBolus(clicks: 2)
        #expect(client.cancel == nil && !rig.link.sent.contains { if case .cancel = $0 { true } else { false } })
        model.closeResult()
        guard case .home = model.slimScreen else { return #expect(Bool(false), "closed") }
        #expect(client.canCancel)
        let id = try #require(client.sent?.id)
        func outcome(_ outcome: OutcomeToken, _ delivered: Int?) {
            rig.link.say(
                .bolusOutcome(
                    BolusOutcomePayload(
                        requestId: id, outcome: outcome, requestedMilliunits: 4000, deliveredMilliunits: delivered,
                        message: nil, sentAt: Rig.now)))
        }
        outcome(.delivering, nil)
        guard case .home = model.slimScreen else { return #expect(Bool(false), "still going") }
        outcome(.stopped, 1500)
        guard case .result(let sent) = model.slimScreen else { return #expect(Bool(false), "how it ended") }
        let result = BolusWords.result(sent, client.facts, noPumpScreen: false)
        #expect(result.headline == "Stopped" && result.detail == "1.50 U delivered" && result.tone == .warning)
        shows(rig, "result-stopped")
        model.settings.isSlim = true
        // A bolus started elsewhere meanwhile has its Cancel before that.
        rig.hear(
            active: ActiveBolus(requestedMilliunits: 1000, deliveredMilliunits: nil, startedAt: Rig.now - 2),
            bolus: true, block: .bolusInProgress)
        guard case .home = model.slimScreen else { return #expect(Bool(false), "the other bolus") }
        rig.hear(bolus: true)
        model.closeResult()
        guard case .home = model.slimScreen else { return #expect(Bool(false), "done") }
        #expect(client.sent == nil)
    }

    /// The gear menu's items, as a list: the other size is first, whichever is on.
    @Test func theGearMenu() {
        let rig = Rig(paired: true)
        rig.hear(alerts: [alert("a", "Low insulin", .info)], bolus: true)
        for isSlim in [false, true] {
            rig.model.settings.isSlim = isSlim
            draw(
                VStack(alignment: .leading) { PanelMenuItems(model: rig.model) }.padding(8),
                "menu-\(isSlim ? "slim" : "full")", size: CGSize(width: 180, height: 230))
        }
    }

    /// The larger step's label is what it adds, for every increment the phone has.
    @Test func theLargerStepSaysWhatItAdds() {
        let grams = [1, 5, 10, 15].map { CoarseStep(step: $0, about: 10) }
        #expect(grams.map(\.total) == [10, 10, 20, 30])
        #expect(grams.map(\.count) == [10, 2, 2, 2])
        #expect([50, 100, 500, 1000].map { CoarseStep(step: $0, about: 1000).total } == [1000, 1000, 1000, 2000])
        #expect(CoarseStep(step: 0, about: 10).total == 10)
    }

    /// The first screen with a day like any other on it, to lay beside the Live Activity's.
    @Test func theSlimPanelsFirstScreen() {
        let rig = Rig(paired: true)
        rig.model.settings.chartHours = 8
        rig.hear(mgdl: 222, trend: .falling, bolus: true)
        rig.history(hours: 8)
        shows(rig, "first")
    }

    /// The Live Activity thins its dots to fit iOS's limit on its size. The Mac has none, so both panels draw them all.
    @Test func theSlimChartDrawsEveryReading() {
        let rig = Rig(paired: true)
        rig.hear(bolus: true)
        rig.history(hours: 12)
        // One every five minutes, and the newest, which comes with the status.
        for (hours, count) in [(3, 37), (6, 73), (8, 97), (12, 145), (24, 145)] {
            rig.model.settings.chartHours = hours
            let card = GlucoseChart(client: rig.model.client, hours: hours, isCard: true).shown
            #expect(card.count == count, "\(hours) h")
            #expect(card == GlucoseChart(client: rig.model.client, hours: hours).shown)
            shows(rig, "first-\(hours)h")
        }
    }

    @Test func theChartButtonGoesRound() {
        let settings = Rig().model.settings
        #expect(settings.chartHours == 3)
        var seen: [Int] = []
        for _ in MacSettings.chartHourOptions {
            settings.nextChartHours()
            seen.append(settings.chartHours)
        }
        #expect(seen == [6, 8, 12, 24, 3])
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

    /// A bolus puts the item on a dark pill, light text and all, on any menu bar.
    @Test func theBolusPill() throws {
        let rig = Rig(paired: true)
        rig.model.settings.menuBar = [.glucose, .trend, .iob, .alerts]
        rig.hear(alerts: [alert("a", "Cartridge low", .warning)], bolus: true)
        #expect(!rig.model.menuBar.bolusMarked, "only while there is one")
        let snapshot = rig.model.menuBar
        let states: [(String, MenuBarContent.Bolus)] = [
            ("going", .going(milliunits: 550, isCurrent: true)), ("old", .going(milliunits: 550, isCurrent: false)),
            ("check", .check("Check the pump"))
        ]
        for (name, bolus) in states {
            var content = snapshot
            content.bolus = bolus
            #expect(content.bolusMarked)
            let pill = StatusItemController.pill(content, colors: true)
            #expect(!pill.isTemplate, "the menu bar must not repaint it in one color")
            #expect(
                pill.representations.map(\.pixelsWide) == [Int(pill.size.width), Int(pill.size.width) * 2],
                "drawn already, for both kinds of screen")
            #expect(pill.size.height <= NSStatusBar.system.thickness)
            #expect(pill.size.width > StatusItemController.title(content, colors: true).size().width)
            draw(
                VStack(spacing: 0) {
                    ForEach([Color(white: 0.95), Color(red: 0.25, green: 0.47, blue: 0.7), .black], id: \.self) { bar in
                        Image(nsImage: pill).frame(maxWidth: .infinity, maxHeight: .infinity).background(bar)
                    }
                }, "menubar-\(name)", size: CGSize(width: 260, height: 84))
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
        #expect(!settings.isSlim)
        settings.isSlim = true
        let again = MacSettings(defaults: defaults)
        #expect(again.menuBar == [.iob, .glucose])
        #expect(again.details.isEmpty, "an emptied list stays empty")
        #expect(again.chartHours == 12)
        #expect(!again.notifiesAlerts)
        #expect(!again.colorsGlucose)
        #expect(again.isSlim)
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
