import Foundation
import RemoteProtocol
import Testing
import faBolusCore

@testable import RemoteClient
@testable import WatchContent

/// Alerts on the watch: a card for each, one buzz, and the ways a card may and may not be closed.
@MainActor
@Suite struct AlertFlowTests {
    private func watch(_ alerts: [AlertItem]) -> Watch {
        let watch = Watch()
        watch.alerts = alerts
        watch.status()
        watch.pass(1.2)
        return watch
    }

    /// Each keeps a card of its own, the most serious on top, with one buzz for them all; listed again they aren't
    /// announced again, and one that comes back is.
    @Test func eachAlertHasItsOwnCardAndIsAnnouncedOnce() {
        let watch = watch([alert("a"), alert("b", .critical), alert("c", .info)])
        #expect(watch.flow.cards.map(\.id) == ["c", "a", "b"])
        #expect(watch.buzzes == [.critical])
        watch.pass(10)
        #expect(watch.buzzes.count == 1 && watch.flow.cards.count == 3)
        watch.alerts = []
        watch.status()
        watch.pass(4)
        #expect(watch.flow.cards.isEmpty, "cleared elsewhere, they close themselves one by one")
        watch.alerts = [alert("a")]
        watch.status()
        #expect(watch.flow.card?.id == "a" && watch.buzzes == [.critical, .warning])
    }

    @Test func aQuietAlertIsOnlyListed() {
        var quiet = alert("q")
        quiet.intent = .quiet
        let watch = watch([quiet])
        #expect(watch.flow.cards.isEmpty && watch.buzzes.isEmpty && watch.client.alerts.items.count == 1)
    }

    /// A tap already on its way as the card comes up isn't the card's.
    @Test func aCardJustShownTakesNoTap() {
        let watch = Watch()
        watch.alerts = [alert("a", clear: true)]
        watch.status()
        watch.flow.pressCard()
        watch.flow.closeCard()
        #expect(watch.flow.cards.count == 1 && !watch.phone.sent.contains { $0.kind == .dismiss })
        watch.pass(1.2)
        watch.flow.pressCard()
        #expect(watch.flow.cards.isEmpty && watch.phone.sent.contains { $0.kind == .dismiss })
        #expect(watch.flow.banner.shown?.text == "Clearing")
    }

    /// Closing a card with Clear clears nothing.
    @Test func closingIsntClearing() {
        let watch = watch([alert("a", clear: true)])
        watch.flow.closeCard()
        #expect(watch.flow.cards.isEmpty && !watch.phone.sent.contains { $0.kind == .dismiss })
        #expect(watch.client.alerts.items.count == 1, "it stays listed")
    }

    /// From the list, what becomes of the clear is said there, and the list keeps the alert until the pump confirms.
    @Test func aClearFromTheList() {
        let watch = watch([alert("a", clear: true)])
        watch.flow.closeCard()
        watch.flow.open(watch.client.alerts.items[0])
        watch.flow.pressCard()
        #expect(watch.flow.banner.shown == nil && watch.client.alerts.notes["a"] == .sending)
        #expect(watch.client.alerts.items.count == 1)
    }

    @Test func aClearThatCantGoSaysSo() {
        let watch = watch([alert("a", clear: true)])
        watch.phone.connected = false
        watch.flow.pressCard()
        #expect(watch.flow.banner.shown?.text == "iPhone not connected. Not cleared")
    }

    /// One that repeats on the phone until acknowledged closes only by its button.
    @Test func anAlarmMustBeAnswered() {
        let watch = watch([alert("alarm", .critical, [.acknowledge])])
        #expect(watch.flow.offer(watch.flow.card!).mustAnswer)
        watch.flow.closeCard()
        #expect(watch.flow.cards.count == 1)
        watch.flow.pressCard()
        #expect(watch.flow.cards.isEmpty && watch.answers == [.acknowledge])
    }

    /// Out of reach the button still closes it, so the watch is never held on it, and says it wasn't cleared.
    @Test func anAlarmsButtonAlwaysCloses() {
        let watch = watch([alert("alarm", .critical, [.acknowledge])])
        watch.phone.connected = false
        watch.flow.pressCard()
        #expect(watch.flow.cards.isEmpty && watch.flow.banner.shown?.text == "iPhone not connected. Not cleared")
    }

    /// Over a bolus, an alarm never stands between the user and Cancel, or what they were entering.
    @Test func anAlarmOverABolusCanBeClosed() {
        let entering = Watch()
        entering.flow.pressStart()
        entering.enter(carbs: 30)
        entering.alerts = [alert("alarm", .critical, [.acknowledge])]
        entering.status()
        entering.pass(1.2)
        entering.flow.closeCard()
        #expect(entering.flow.cards.isEmpty && entering.answers.isEmpty)
        #expect(entering.flow.step == .entry && entering.client.draft?.carbsGrams == 30)

        let going = Watch()
        going.send()
        going.alerts = [alert("alarm", .critical, [.acknowledge])]
        going.status()
        going.pass(1.2)
        going.flow.closeCard()
        #expect(going.flow.cards.isEmpty && going.flow.button.cancel != nil)
    }

    // MARK: A missed meal

    @Test func bolusOnAMissedMealOpensTheEntry() {
        let watch = watch([alert("meal", .warning, [.bolus, .dismiss], prefill: 40)])
        watch.flow.pressCard()
        #expect(watch.answers == [.bolus] && watch.flow.cards.isEmpty)
        #expect(watch.flow.step == .entry && watch.client.draft?.carbsGrams == 40)
        #expect(watch.boluses.isEmpty, "it never doses")
    }

    /// Over a bolus being entered it goes back to that, and fills it in only while it's empty.
    @Test(arguments: [0, 30]) func bolusOnACardOverABolusKeepsIt(entered: Int) {
        let watch = Watch()
        watch.flow.pressStart()
        watch.enter(carbs: entered)
        watch.alerts = [alert("meal", .warning, [.bolus, .dismiss], prefill: 40)]
        watch.status()
        watch.pass(1.2)
        watch.flow.pressCard()
        #expect(watch.flow.step == .entry && watch.client.draft?.carbsGrams == (entered == 0 ? 40 : entered))
        #expect(watch.answers == [.bolus])
    }

    /// When a bolus can't start nothing is sent, and the card stays and says why.
    /// The Crown still turns with a card or a warning over the entry: the dose under it stays.
    @Test func theAmountStaysWhileCovered() {
        let watch = Watch()
        watch.status()
        watch.flow.pressStart()
        watch.flow.stepAmount(up: true)
        let entered = watch.client.draft
        #expect(entered != nil)
        watch.alerts = [alert("a")]
        watch.status()
        watch.pass(1.2)
        #expect(watch.flow.card != nil)
        watch.flow.stepAmount(up: true)
        #expect(watch.client.draft?.carbsGrams == entered?.carbsGrams)
        watch.flow.closeCard()
        watch.flow.stepAmount(up: true)
        #expect((watch.client.draft?.carbsGrams ?? 0) > (entered?.carbsGrams ?? 0))
    }

    @Test func bolusOnACardWhenItCantStart() {
        let watch = watch([alert("meal", .warning, [.bolus, .dismiss])])
        watch.block = .cartridgeNotReady
        watch.status()
        watch.flow.pressCard()
        #expect(watch.flow.cards.count == 1 && watch.answers.isEmpty)
        #expect(watch.flow.banner.shown?.text == "Cartridge not ready")
    }

    @Test func closingAMissedMealDismissesIt() {
        let watch = watch([alert("meal", .warning, [.bolus, .dismiss])])
        watch.flow.closeCard()
        #expect(watch.answers == [.dismiss] && watch.flow.cards.isEmpty)
    }

    // MARK: Notifications sent on from the phone

    /// The app announces what it lists itself; anything else is the notification's to announce.
    @Test func onlyAnAlertItListsIsLeftToTheCard() {
        var quiet = alert("quiet")
        quiet.intent = .quiet
        let watch = watch([alert("a"), quiet])
        #expect(watch.flow.announces("a"))
        #expect(!watch.flow.announces("a.repeat"), "a repeat is felt again, as its card came up only once")
        #expect(!watch.flow.announces("quiet") && !watch.flow.announces("new"))
        watch.pass(65, quiet: true)
        #expect(!watch.flow.announces("a"), "the phone has gone quiet, so its list may be old")
    }

    @Test func aNotificationOpensItsAlert() {
        let watch = watch([alert("a"), alert("meal", .warning, [.bolus, .dismiss], prefill: 40)])
        #expect(!watch.flow.openNotification(["gone"], bolus: false))
        #expect(watch.flow.openNotification(["a"], bolus: true))
        #expect(watch.flow.card?.id == "a" && watch.answers.isEmpty, "it offers no bolus")
        #expect(watch.flow.openNotification(["meal"], bolus: true))
        #expect(watch.flow.step == .entry && watch.client.draft?.carbsGrams == 40 && watch.boluses.isEmpty)
    }

    // MARK: The screens

    @Test func theScreensAreThePhonesWithoutTheClock() {
        let watch = Watch()
        watch.screens = [.clock, .details, .bolusOnly]
        watch.opensOn = .details
        watch.config()
        watch.flow.tick()
        #expect(watch.flow.screenOrder == [.details, .bolusOnly])
        #expect(watch.flow.screen == .details, "the one it was on is no longer shown")
        watch.mgdl = 110
        watch.status()
        watch.send()
        #expect(watch.flow.screen == .bolusOnly, "where the button, and its Cancel, are")
    }

    @Test func itOpensOnTheScreenChosenOnce() {
        let watch = Watch(live: false)
        watch.opensOn = .history
        watch.phone.connected = true
        watch.config()
        watch.flow.tick()
        #expect(watch.flow.screen == .history)
        watch.flow.screen = .details
        watch.pass(3)
        #expect(watch.flow.screen == .details)
    }

    @Test func aTapOnTheChartGoesRoundItsSpans() {
        let watch = Watch()
        #expect(watch.flow.chartHours == 3)
        watch.flow.nextChartHours()
        #expect(watch.flow.chartHours == 6)
        watch.flow.nextChartHours()
        #expect(watch.flow.chartHours == 3)
    }

    /// Warnings queue under the newest, at most three, and a tap already on its way doesn't close one.
    @Test func warningsWaitTheirTurn() {
        var banner = Banner()
        func at(_ seconds: Double) -> ClientTime { ClientTime(wall: start, uptime: seconds) }
        banner.note("n", at(0))
        for (i, text) in ["1", "2", "3", "4", "3"].enumerated() { banner.warn(text, at(Double(i))) }
        #expect(banner.shown?.text == "3")
        banner.close(at(4.1))
        #expect(banner.shown?.text == "3")
        banner.close(at(5))
        #expect(banner.shown?.text == "4")
        banner.close(at(5.1))
        #expect(banner.shown?.text == "4")
        banner.close(at(6))
        banner.close(at(7))
        #expect(banner.shown == nil)
    }
}
