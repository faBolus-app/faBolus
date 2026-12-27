import Foundation
import Observation
import RemoteClient
import RemoteContent
import RemoteProtocol
import StatusContent
import faBolusCore

/// Which of the watch app's screens is up and what a tap on it does: the Garmin app's flow (faBolusGarmin `Nav`,
/// `BolusFlow`), over the same client the Mac app uses. The views draw from this and hold no rules of their own.
@Observable @MainActor
public final class WatchFlow {
    public let client: RemoteClient

    /// Where the bolus being entered stands; `nil` with none.
    public enum Step: Sendable, Hashable { case intro, entry, question, confirm, extend }
    public private(set) var step: Step?
    /// The question as it was shown. When the doses move under the user it is asked again rather than answered.
    public private(set) var asked: DoseDraft.Question?
    /// Why the question is no longer the one shown.
    public enum QuestionChange: Sendable, Equatable { case otherDoses, gone }
    /// How far the Crown has been turned to confirm the dose: 1 sends it.
    public private(set) var turned = 0.0
    /// The Crown has been still since the dose came up. It set the amount a moment ago, and what is left of that turn must
    /// not count here.
    public private(set) var crownIsReady = false
    /// How many of 1, 2, 3 have been tapped, in order: the way to confirm for those who can't turn the Crown.
    public private(set) var taps = 0
    /// The dose is confirmed, and the watch is asked whether its wearer may bolus. Nothing has been sent yet.
    public private(set) var isChecking = false
    @ObservationIgnored private var check = 0
    /// The dose came from a question, which going back returns to.
    private var confirmFollowsQuestion = false
    /// The request on a screen of its own: it needs the user, or it couldn't be sent.
    public private(set) var showsRequest = false
    /// What the phone asked can't be confirmed from here any more.
    public private(set) var cantConfirm = false
    /// The newest on top.
    public private(set) var cards: [AlertCard] = []
    public private(set) var banner = Banner()
    /// The screen shown under all of these.
    public var screen: ScreenToken = .glance
    /// The watch's own reading, shown while the phone doesn't answer. Nothing about a bolus is worked out from it.
    public var ownReading: OwnReading?
    /// Why there's none, when the user can do something about it.
    public var ownReadingProblem: String?
    /// What the watch reads by itself and how that goes, a name and a few words each, for the Details screen.
    public var ownLines: [(name: String, text: String)] = []
    /// The span the chart shows, by its place in the phone's list.
    private var chartIndex = 0

    public enum Buzz: Sendable, Equatable { case critical, warning, confirmed }
    @ObservationIgnored public var onBuzz: (Buzz) -> Void = { _ in }

    @ObservationIgnored private let wearer: any WearerCheck
    @ObservationIgnored private let introSeen: () -> Bool
    @ObservationIgnored private let sawIntro: () -> Void
    /// The state the request's screen last came up for, so it comes once for each.
    @ObservationIgnored private var shownRequest: String?
    /// The bolus button asked the phone, when, and whether it went.
    private var ask: (at: ClientTime, went: Bool)?
    @ObservationIgnored private var toldCancelLost = false
    @ObservationIgnored private var lookedAwayAt: ClientTime?
    @ObservationIgnored private var settledScreen = false
    @ObservationIgnored private var waitsToOpenEntry = false

    /// The screens this app has. The phone's own order may name the clock, which a watch app can't be.
    static let screens: [ScreenToken] = [.glance, .glucose, .bolusOnly, .alerts, .history, .details]
    static let askSeconds = 12
    static let notSentSeconds = 3

    /// - Parameters:
    ///   - wearer: asked before each bolus request is sent, when the phone has that on. A cancel never waits for it.
    ///   - introSeen: the first bolus's note has been shown on this watch.
    ///   - sawIntro: remembers that it was.
    public init(
        client: RemoteClient, wearer: any WearerCheck, introSeen: @escaping () -> Bool,
        sawIntro: @escaping () -> Void
    ) {
        self.client = client
        self.wearer = wearer
        self.introSeen = introSeen
        self.sawIntro = sawIntro
        client.onAlerts = { [weak self] in self?.announce($0) }
        // At once, not at the next tick: with the wrist down there may be none.
        client.onOutcome = { [weak self] in self?.noticeRequest() }
        openFirstScreen()
    }

    // MARK: The screens

    public var screenOrder: [ScreenToken] {
        let chosen = (client.config?.screenOrder ?? []).filter(Self.screens.contains)
        return chosen.isEmpty ? [.glance, .alerts, .history, .details] : chosen
    }

    /// The one the phone says to open on, once its settings are known; the user's own swipes stand after that.
    private func openFirstScreen() {
        if !settledScreen, let config = client.config {
            settledScreen = true
            screen = config.defaultScreen
        }
        if !screenOrder.contains(screen) { screen = screenOrder[0] }
    }

    /// The screen with the bolus button, where a request sent from anywhere shows.
    var bolusScreen: ScreenToken {
        func has(_ screen: ScreenToken) -> Bool { screen == .glance || screen == .bolusOnly }
        return has(screen) ? screen : screenOrder.first(where: has) ?? screen
    }

    public var chartHours: Int {
        let hours = client.config?.chartHours ?? []
        return hours.isEmpty ? 3 : hours[chartIndex % hours.count]
    }

    public func nextChartHours() {
        client.acted()
        chartIndex = (chartIndex + 1) % max(1, client.config?.chartHours.count ?? 1)
    }

    /// The phone speaks for itself now, so its reading is shown however old it is.
    public var phoneAnswers: Bool { client.contact.isLive(now: client.now) && client.status?.isKept == false }

    /// What the glucose is drawn from at `date`: what the phone said, or the watch's own reading while the phone is away and
    /// that is newer.
    /// - Parameter readings: with the readings for a chart.
    public func snapshot(at date: Date, readings: Bool = false) -> StatusSnapshot? {
        let phone = client.facts(at: date).snapshot(readings: readings ? client.readings : [])
        return phoneAnswers ? phone : OwnReading.fill(phone, with: ownReading, at: date)
    }

    // MARK: Time

    /// The app came to the front or left it, the wrist's turns included. A bolus being entered stays through a glance
    /// away, and is dropped after a longer one: nothing the user can't remember entering waits to be sent.
    public func looking(_ on: Bool) {
        client.looking(on)
        guard on else {
            lookedAwayAt = client.now
            return
        }
        if let away = lookedAwayAt, client.now.wall - away.wall > ArmedDose.lifetimeSeconds, step != nil {
            leaveBolus()
        }
        lookedAwayAt = nil
        tick()
    }

    /// Once a second while the app is in front.
    public func tick() {
        client.tick()
        let now = client.now
        banner.tick(now)
        openFirstScreen()
        closeClearedCard()
        if step == .confirm, client.armBlock != nil { startOver() }
        if let ask, askText(ask) == nil { self.ask = nil }
        noticeLostCancel()
        noticeRequest()
        // It ended while its screen was up: said there for a moment, then on the screen beneath.
        if showsRequest, let sent = client.sent, sent.stage == .phone(.delivered) { showsRequest = false }
        if showsRequest, client.sent == nil { showsRequest = false }
    }

    // MARK: The bolus button

    public var button: BolusButton { .of(client, asked: ask.flatMap(askText)) }

    private func askText(_ ask: (at: ClientTime, went: Bool)) -> String? {
        let waited = client.now.uptime - ask.at.uptime
        guard ask.went else { return waited < Double(Self.notSentSeconds) ? "Not sent. Try again" : nil }
        let heard = client.contact.lastHeard.map { $0.uptime >= ask.at.uptime } ?? false
        return !heard && waited < Double(Self.askSeconds) ? "Checking iPhone" : nil
    }

    /// The button, or its start half. A blocked one asks the phone, when its answer could change that.
    public func pressStart() {
        client.acted()
        if client.reviewOffered { return client.beginReview() }
        switch client.startBlock {
        case nil: openEntry()
        case .phoneNotAnswering, .phoneCantHear, .phoneNotConnected: ask = (client.now, client.askNow())
        default: break
        }
    }

    /// The user asked for the entry from outside the app, before the phone has answered. It opens only where the button would
    /// open it, over a screen with nothing else going on.
    /// - Returns: false while the phone's answer may still allow it.
    public func openEntryWhenReady() -> Bool {
        let isWaiting = waitsToOpenEntry
        waitsToOpenEntry = false
        guard step == nil, cards.isEmpty, !showsRequest, client.review == nil else { return true }
        // Moved to another screen while it waited: they no longer want it.
        if isWaiting, screen != bolusScreen { return true }
        screen = bolusScreen
        switch client.startBlock {
        case nil: openEntry()
        case .phoneNotAnswering, .phoneNotConnected:
            waitsToOpenEntry = true
            return false
        // The button on the screen says why not.
        default: break
        }
        return true
    }

    public func pressCancel() {
        toldCancelLost = false
        let own = client.sent?.isGoing == true
        client.cancelBolus()
        let noScreen = BolusWords.noPumpScreen(client)
        if client.cancel == .notSent {
            toldCancelLost = true
            banner.warn(Self.cancelNotSent(noScreen), client.now)
        } else if !client.contact.isLive(now: client.now) {
            banner.warn(
                noScreen
                    ? "May not reach the iPhone. Cancel in faBolus" : "May not reach the iPhone. Stop it on the pump",
                client.now)
            client.askNow()
        } else if !own {
            banner.note("Cancel sent", client.now)
        }
    }

    private static func cancelNotSent(_ noScreen: Bool) -> String {
        noScreen ? "Cancel not sent. Cancel in faBolus" : "Cancel not sent. Stop it on the pump"
    }

    /// A cancel that was handed over and then failed: the user has looked away from the button by now.
    private func noticeLostCancel() {
        guard client.cancel == .notSent else { return toldCancelLost = false }
        guard !toldCancelLost else { return }
        toldCancelLost = true
        banner.warn(Self.cancelNotSent(BolusWords.noPumpScreen(client)), client.now)
    }

    public func closeBanner() { banner.close(client.now) }

    // MARK: Entering a bolus

    private func openEntry(from alert: AlertItem? = nil) {
        guard !checksWearer || wearer.isPossible else {
            return banner.warn("To bolus, first set a passcode on this watch", client.now)
        }
        if let alert { client.answer(alert, .bolus) } else { client.beginBolus() }
        guard client.draft != nil else { return }
        showsRequest = false
        cantConfirm = false
        asked = nil
        startOver()
        step = introSeen() ? .entry : .intro
    }

    public func continueFromIntro() {
        guard step == .intro else { return }
        sawIntro()
        step = .entry
    }

    public func toggleMode() {
        client.edit { draft, _ in draft.setMode(draft.mode == .units ? .carbs : .units) }
    }

    /// − and +, or the Crown, which can still turn while something else covers the entry.
    public func stepAmount(up: Bool) {
        guard step == .entry, cards.isEmpty, banner.shown?.isWarning != true else { return }
        client.edit { $0.step(up: up, $1) }
    }

    /// Deliver on the entry does something: it opens a question, or a dose to confirm.
    public var canGoOn: Bool {
        guard let draft = client.draft, client.startBlock == nil else { return false }
        return draft.question(client.facts) != nil || draft.isReady(client.facts)
    }

    /// Deliver on the entry. Its questions are asked again each time: an answer holds for the attempt it was given in.
    public func goOn() {
        client.edit { draft, _ in draft.askAgain() }
        guard canGoOn else { return }
        asked = client.draft?.question(client.facts)
        if asked != nil { step = .question } else { confirm(afterQuestion: false) }
    }

    /// The doses changed since the question was shown, or it no longer applies: that is said first, and a tap then
    /// answers nothing.
    public var questionChange: QuestionChange? {
        guard step == .question else { return nil }
        guard let now = client.draft?.question(client.facts) else { return .gone }
        return now == asked ? nil : .otherDoses
    }

    /// The user has read that it changed: the question again with its new doses, or back to the entry with none.
    public func sawQuestionChange() {
        guard questionChange == .otherDoses else {
            step = .entry
            return
        }
        asked = client.draft?.question(client.facts)
    }

    public func answer(yes: Bool) {
        guard step == .question, questionChange == nil, let asked,
            WatchWords.answers(asked, client.facts).first(where: { $0.yes == yes })?.isOffered == true
        else { return }
        client.edit { _ = $0.answer(asked, yes: yes, $1) }
        // One question can lead to the other.
        self.asked = client.draft?.question(client.facts)
        if self.asked == nil { confirm(afterQuestion: true) }
    }

    private func confirm(afterQuestion: Bool) {
        startOver()
        confirmFollowsQuestion = afterQuestion
        step = client.arm() ? .confirm : .entry
    }

    // MARK: Confirming

    /// How long the Crown has to be still before a turn counts, or starts over. At first also longer than a dose must have
    /// been up to be sent (`ArmedDose.settleSeconds`).
    public var restSeconds: Double { crownIsReady ? 0.4 : 0.9 }

    /// The Crown stands `turns` from where it last rested, either way. One whole turn without a rest confirms the dose, once
    /// the watch says its wearer may when the phone wants that asked.
    public func turnCrown(_ turns: Double) {
        guard step == .confirm, !isChecking else { return }
        guard crownIsReady, client.armBlock == nil, cards.isEmpty, banner.shown?.isWarning != true else {
            return startOver()
        }
        turned = min(1, abs(turns))
        guard turned == 1 else { return }
        onBuzz(.confirmed)
        confirmed()
    }

    /// The Crown has been still for `restSeconds`: what was turned is let go, and the next turn starts from here.
    public func crownRested() {
        guard step == .confirm, !isChecking else { return }
        turned = 0
        crownIsReady = true
    }

    /// A tap on 1, 2 or 3. In order it counts, out of order it starts over; the third confirms, as a turn of the Crown does.
    public func tap(_ number: Int) {
        guard step == .confirm, client.armBlock == nil else { return startOver() }
        guard !isChecking else { return }
        guard number == taps + 1 else { return startOver() }
        taps += 1
        if taps == 3 { confirmed() }
    }

    private func confirmed() {
        guard let dose = client.armed else { return startOver() }
        isChecking = true
        guard checksWearer else { return checked(true, dose, check) }
        check += 1
        wearer.ask { [weak self, check] mayBolus in self?.checked(mayBolus, dose, check) }
    }

    /// Set on the phone, off at first.
    private var checksWearer: Bool { client.config?.checkWearer == true }

    /// The dose is to be confirmed from the start. Nothing asked for so far is sent.
    private func startOver() {
        taps = 0
        turned = 0
        crownIsReady = false
        guard isChecking else { return }
        isChecking = false
        wearer.stop()
    }

    /// Only the dose that was confirmed goes, with nothing having come up over it while the passcode was entered.
    /// Whatever else would hold it back is judged again as it is sent.
    private func checked(_ mayBolus: Bool, _ dose: ArmedDose, _ number: Int) {
        guard isChecking, number == check else { return }
        isChecking = false
        startOver()
        guard mayBolus else {
            return banner.warn("Not sent. The watch needs its passcode before a bolus", client.now)
        }
        guard cards.isEmpty else { return banner.note("Not sent. Confirm it again", client.now) }
        guard step == .confirm, client.armed == dose, client.deliver() else { return }
        step = nil
        asked = nil
        // Nothing went: that is said on a screen of its own. Otherwise the bolus button's screen shows it from here.
        showsRequest = client.sent?.stage == .notSent
        if !showsRequest { screen = bolusScreen }
    }

    /// The shares now and durations offered for this dose; empty when it can't be extended from here.
    public var extendChoices: [Int: [TimeInterval]] { client.armed?.extendChoices(client.facts) ?? [:] }

    public func openExtend() {
        guard step == .confirm, !extendChoices.isEmpty else { return }
        startOver()
        step = .extend
    }

    /// What the extended screen starts on: the split chosen, or half now over two hours, or the nearest that fits.
    public var extendStart: ExtendedBolus.Choice? {
        if let chosen = client.armed?.extended {
            return .init(nowPercent: chosen.nowPercent, duration: TimeInterval(chosen.durationSeconds))
        }
        let choices = extendChoices
        guard let percent = choices.keys.min(by: { (abs($0 - 50), $0) < (abs($1 - 50), $1) }),
            let duration = choices[percent]?.min(by: { (abs($0 - 7200), $0) < (abs($1 - 7200), $1) })
        else { return nil }
        return .init(nowPercent: percent, duration: duration)
    }

    /// The next choice one step along, by its share or its duration, among those that fit; the same at either end.
    public func extendStep(_ from: ExtendedBolus.Choice, share: Bool, up: Bool) -> ExtendedBolus.Choice {
        let choices = extendChoices
        func next<T: Comparable>(_ options: [T], after current: T) -> T {
            (up ? options.filter { $0 > current }.min() : options.filter { $0 < current }.max()) ?? current
        }
        if share {
            let fit = choices.filter { $0.value.contains(from.duration) }.map(\.key)
            return .init(nowPercent: next(fit, after: from.nowPercent), duration: from.duration)
        }
        return .init(
            nowPercent: from.nowPercent, duration: next(choices[from.nowPercent] ?? [], after: from.duration))
    }

    /// Takes the split to the confirm, whose 1, 2, 3 sends it. `nil`: all of it now again.
    public func extend(_ choice: ExtendedBolus.Choice?) {
        guard step == .extend || step == .confirm else { return }
        guard client.extend(choice) else { return }
        startOver()
        step = .confirm
    }

    // MARK: Going back

    /// Back one screen of the bolus being entered. Nothing is sent.
    public func back() {
        client.acted()
        switch step {
        case .extend:
            startOver()
            step = .confirm
        case .confirm:
            client.disarm()
            startOver()
            guard client.draft != nil else { return leaveBolus() }
            client.edit { draft, _ in draft.askAgain() }
            asked = confirmFollowsQuestion ? client.draft?.question(client.facts) : nil
            step = asked == nil ? .entry : .question
        case .question: step = .entry
        case .entry, .intro: leaveBolus()
        case nil: break
        }
    }

    private func leaveBolus() {
        client.endBolus()
        step = nil
        asked = nil
        startOver()
    }

    // MARK: The request

    /// The request ended in something the user has to read or answer: its screen comes up over whatever shows, once for
    /// each state it reaches, with a buzz, as they no longer look at it. Not over a bolus being entered.
    private func noticeRequest() {
        guard let sent = client.sent, sent.needsUser, sent.stage != .notSent, sent.changedRecently(client.now) else {
            return
        }
        let key = "\(sent.id) \(sent.stage)"
        guard key != shownRequest else { return }
        shownRequest = key
        guard step == nil, !showsRequest else { return }
        cantConfirm = false
        showsRequest = true
        onBuzz(.warning)
    }

    /// The phone asked something about the dose it didn't send, and it can still be answered.
    public var offersGoOn: Bool { !cantConfirm && client.sent?.isConfirmable(client.now) == true }

    /// The same dose to confirm again, with what the phone asked answered. Never sent from here.
    public func confirmAgain() {
        guard showsRequest, offersGoOn else { return }
        guard client.goOn() else { return cantConfirm = true }
        showsRequest = false
        startOver()
        confirmFollowsQuestion = false
        step = .confirm
    }

    public func closeRequest() {
        client.acted()
        showsRequest = false
        client.forgetSettled()
    }

    // MARK: The review

    /// The review's one button.
    public enum ReviewButton: Sendable, Equatable {
        case clear, readAgain, cancelBolus
        public var label: String {
            switch self {
            case .clear: return "Clear, allow bolus"
            case .readAgain: return "Read again"
            case .cancelBolus: return "Cancel bolus"
            }
        }
    }

    public var reviewButton: ReviewButton? {
        guard let review = client.review else { return nil }
        switch review.stage {
        case .shown: return review.canClear(client.facts) ? .clear : .readAgain
        case .answered(.stale), .noAnswer, .none(.pumpNotRead): return .readAgain
        case .none(.bolusRunning): return .cancelBolus
        case .reading, .clearing, .none, .answered: return nil
        }
    }

    public func pressReview() {
        switch reviewButton {
        case .clear: client.clearReviewed()
        case .readAgain: client.beginReview()
        case .cancelBolus: pressCancel()
        case nil: break
        }
    }

    public func closeReview() {
        client.acted()
        client.endReview()
    }

    // MARK: Alerts

    /// Each new alert gets a card of its own, the most serious on top, and one buzz for them all.
    private func announce(_ fresh: [AlertItem]) {
        let now = client.now
        for alert in BolusWords.bySeverity(fresh).reversed() {
            cards.removeAll { $0.id == alert.id }
            cards.append(
                AlertCard(
                    alert: alert, fromList: false, overBolus: step != nil || showsRequest, shownAt: now.uptime))
        }
        if !fresh.isEmpty { onBuzz(fresh.contains { $0.severity == .critical } ? .critical : .warning) }
    }

    /// One opened from the Alerts screen, or from its notification.
    public func open(_ alert: AlertItem) {
        client.acted()
        cards.removeAll { $0.id == alert.id }
        // Opened on purpose, so a tap on it is meant for it.
        cards.append(
            AlertCard(
                alert: alert, fromList: true, overBolus: step != nil || showsRequest,
                shownAt: client.now.uptime - AlertCard.settleSeconds))
    }

    /// This app announces the alert a notification from the phone is about, so the notification need not as well. Only one
    /// it lists and was asked to announce: anything else is left to the notification, as twice is better than never.
    /// - Parameter identifier: the notification's own. A repeat of an alarm has another, and is announced again: the card
    ///   came up only for the first.
    public func announces(_ identifier: String) -> Bool {
        client.contact.isLive(now: client.now)
            && client.alerts.items.contains { $0.intent == .alert && $0.id == identifier }
    }

    /// The user opened a notification from the phone: its alert's card, if the alert is still there.
    /// - Parameter bolus: they chose Bolus on it, which opens the entry as the card's own button does.
    /// - Returns: false when there's no such alert yet, as before the phone has answered.
    @discardableResult public func openNotification(_ identifiers: [String], bolus: Bool) -> Bool {
        guard let alert = client.alerts.items.first(where: { identifiers.contains($0.id) }) else { return false }
        open(alert)
        if bolus, offer(cards[cards.count - 1]).bolus { pressCard() }
        return true
    }

    public var card: AlertCard? { cards.last }

    public func offer(_ card: AlertCard) -> AlertCard.Offer {
        card.offer(client.alerts.items, known: client.status?.isKept == false, bolusGoing: client.canCancel)
    }

    private func closeClearedCard() {
        guard let card, card.closesItself(offer(card), client.now) else { return }
        cards.removeLast()
    }

    /// The card's button: Bolus or Clear.
    public func pressCard() {
        guard let card = touched(), let alert = client.alerts.items.first(where: { $0.id == card.id }) else { return }
        let offer = offer(card)
        if offer.bolus { return bolus(from: alert) }
        guard offer.clear || offer.acknowledge else { return }
        if offer.clear { client.clear(alert) } else { client.answer(alert, .acknowledge) }
        let went = client.alerts.notes[alert.id] != .notSent
        // The Alerts screen says it beside the alert.
        if !went {
            banner.note("iPhone not connected. Not cleared", client.now)
        } else if !card.fromList {
            banner.note("Clearing", client.now)
        }
        cards.removeLast()
    }

    /// Closing a card, which dismisses an alert that offers it. One that must be answered isn't closed.
    public func closeCard() {
        guard let card = touched() else { return }
        let offer = offer(card)
        guard !offer.mustAnswer else { return }
        if offer.dismisses, let alert = client.alerts.items.first(where: { $0.id == card.id }) {
            client.answer(alert, .dismiss)
            if client.alerts.notes[alert.id] == .notSent {
                banner.note("iPhone not connected. Not dismissed", client.now)
            }
        }
        cards.removeLast()
    }

    /// The card on top, noted as touched; `nil` while it is too new to take a tap.
    private func touched() -> AlertCard? {
        guard let card else { return nil }
        cards[cards.count - 1].touchedAt = client.now.uptime
        return card.takesTap(client.now) ? card : nil
    }

    /// Bolus on an alert. It never doses: it opens the entry, with the alert's suggestion in it, or goes back to the
    /// bolus the card came up over, filling that in only while it is still empty.
    private func bolus(from alert: AlertItem) {
        guard client.startBlock == nil else {
            banner.note(client.startBlock.map { WatchWords.block($0) } ?? "", client.now)
            return
        }
        cards.removeLast()
        guard step != nil else { return openEntry(from: alert) }
        client.answer(alert, .bolus, opensEntry: false)
        if step == .entry || step == .intro {
            client.edit { draft, facts in
                if draft.unitsMilliunits == 0, draft.carbsGrams == 0, draft.foodMilliunits == 0 {
                    draft.prefill(alert, facts)
                }
            }
        }
    }
}
