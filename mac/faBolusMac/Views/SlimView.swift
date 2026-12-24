import MacContent
import RemoteClient
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// The small panel, laid out as the iPhone's Live Activity: one card of one size, whose screens take each other's place.
/// It has everything the full-size one has, and sends through the same client and the same Confirm.
struct SlimView: View {
    static let size = CGSize(width: 340, height: 168)
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        Self.card {
            switch model.slimScreen {
            case .home: SlimHome(model: model)
            case .bolus: SlimBolus(client: client)
            case .asked(let sent): SlimAsked(client: client, sent: sent)
            case .result(let sent): SlimResult(model: model, sent: sent)
            case .review(let review): SlimReview(client: client, review: review)
            case .alerts: SlimAlerts(model: model)
            case .chart: SlimChart(model: model)
            case .details: SlimDetails(model: model)
            }
        }
    }

    static func card(@ViewBuilder _ content: () -> some View) -> some View {
        content().padding(.horizontal, 14).padding(.vertical, 10).frame(width: size.width, height: size.height)
    }
}

/// The Live Activity's buttons: a capsule, filled across the card for a step's one way on, tinted otherwise.
struct SlimPill: ButtonStyle {
    var color = AppTheme.insulin
    var isProminent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font((isProminent ? Font.body : .callout).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(isEnabled ? (isProminent ? .white : color) : .secondary)
            .padding(.horizontal, 12)
            .frame(maxWidth: isProminent ? .infinity : nil, minHeight: isProminent ? 32 : 24)
            .background(
                isEnabled ? (isProminent ? color : color.opacity(0.22)) : .secondary.opacity(0.15), in: .capsule
            )
            .opacity(configuration.isPressed ? 0.7 : 1).contentShape(.capsule)
    }
}

/// ✕ in a screen's corner: back to the glucose.
private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24).background(.secondary.opacity(0.15), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).accessibilityLabel("Close")
    }
}

/// Never gated, and never asked about.
private struct SlimCancel: View {
    let client: RemoteClient
    var isProminent = true

    var body: some View {
        Button(client.cancel == nil ? "Cancel bolus" : "Cancel again") { client.cancelBolus() }
            .buttonStyle(SlimPill(color: isProminent ? BolusColor.cancel : .red, isProminent: isProminent))
    }
}

private struct SlimGlucose: View {
    let client: RemoteClient
    let size: CGFloat

    var body: some View {
        let content = MenuBarContent(
            [.glucose, .trend], snapshot: client.facts.snapshot(), now: client.now.date, ageBeside: true)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            ForEach(Array(content.pieces.enumerated()), id: \.offset) { index, piece in
                Text(piece.text).font(.system(size: index == 0 ? size : size * 0.65, weight: .bold, design: .rounded))
                    .foregroundStyle(piece.tone.color)
            }
        }
        .lineLimit(1).accessibilityElement(children: .ignore).accessibilityLabel(content.spoken)
    }
}

// MARK: The first screen

/// Glucose over its chart, what the pump has, and the way to a bolus or to stop one.
private struct SlimHome: View {
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                SlimGlucose(client: client, size: 32)
                Spacer(minLength: 0)
                value(.reservoir, "Reservoir", nil).font(.headline)
                PanelMenu(model: model)
            }
            .frame(height: 32)
            HStack(spacing: 8) {
                Text(age).foregroundStyle(.secondary)
                if let going, !isLong {
                    Label {
                        Text(going)
                    } icon: {
                        StatusFigure.bolus.symbol
                    }
                    .foregroundStyle(goingColor).fontWeight(.semibold)
                } else if let said = topAlert == nil ? nil : status {
                    Text(said).foregroundStyle(.orange).help(said)
                }
            }
            .font(.caption).lineLimit(1).minimumScaleFactor(0.7).frame(height: 13)
            if let going, isLong {
                // What has to be read about a bolus takes the chart's place.
                Text(going).font(.callout.weight(.medium)).foregroundStyle(goingColor).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GlucoseChart(client: client, hours: model.settings.chartHours, isSmall: true, hasAxes: false)
                    .frame(maxHeight: .infinity)
            }
            HStack(spacing: 14) {
                value(.iob, "Active insulin", StatusFigure.activeInsulin.symbol)
                value(.battery, "Pump battery", Image(systemName: "battery.75percent"))
                value(.lastBolus, "Last bolus", StatusFigure.bolus.symbol)
            }
            .font(.caption.weight(.semibold)).frame(height: 14)
            bottom.frame(height: 26)
        }
    }

    private var topAlert: AlertItem? { BolusWords.topAlert(client.alerts.items) }

    private var age: String {
        guard let reading = client.status?.payload.glucose, let status = client.status else { return "No reading" }
        let now = client.now.date
        let age = MenuBarContent.age(now.addingTimeInterval(-TimeInterval(status.age(reading, now: client.now))), now)
        return reading.value.backup ? "\(age) ago · backup CGM" : "\(age) ago"
    }

    /// A bolus going, from anywhere, after how its cancel is doing: that it didn't work must never be cut short.
    private var going: String? {
        let isGoing = client.sent?.isGoing == true || client.status?.payload.activeBolus != nil
        let parts = [BolusWords.cancelNote(client), isGoing ? BolusWords.line(client)?.text : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce("") { $0 + ($0.isEmpty ? "" : $0.last == "." ? " " : " · ") + $1 }
    }

    private var isLong: Bool { (going?.count ?? 0) > 36 }

    private var goingColor: Color {
        client.cancel == nil ? BolusWords.line(client)?.tone.color ?? .orange : .orange
    }

    /// Why there can't be a bolus, or what's wrong with the link; `nil` with nothing to say.
    private var status: String? {
        if BolusWords.mayHaveGoneIn(client) {
            return BolusWords.unresolved(noPumpScreen: BolusWords.noPumpScreen(client))
        }
        return BolusButtons.why(client) ?? (model.isLinked ? nil : model.linkText)
    }

    /// As in the menu bar: one past its time is "--".
    private func value(_ value: MenuBarValue, _ name: String, _ symbol: Image?) -> some View {
        let piece = MenuBarContent([value], snapshot: client.facts.snapshot(), now: client.now.date).pieces[0]
        return HStack(spacing: 4) {
            if let symbol { symbol.imageScale(.small) }
            Text(piece.text).monospacedDigit()
        }
        .lineLimit(1).foregroundStyle(piece.tone == .old ? .secondary : .primary).help(name)
        .accessibilityElement(children: .ignore).accessibilityLabel(piece.spoken)
    }

    private var bottom: some View {
        let offered = BolusButtons.offered(client)
        // Two buttons about a bolus take the chart button's room.
        let isCrowded = client.canCancel && offered != .none
        return HStack(spacing: 8) {
            if let topAlert {
                Button {
                    model.tab = .alerts
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: topAlert.severity.symbol)
                        Text(topAlert.title)
                        if client.alerts.items.count > 1 {
                            Text("+\(client.alerts.items.count - 1)").foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout.weight(.semibold)).foregroundStyle(topAlert.severity.color)
                    .lineLimit(1).minimumScaleFactor(0.7).contentShape(.rect)
                }
                .buttonStyle(.plain).help(topAlert.body)
            } else {
                HStack(spacing: 5) {
                    Circle().fill(model.isLinked ? AppTheme.inRange : .orange).frame(width: 7, height: 7)
                    Text(status ?? model.linkText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                .help(status ?? model.linkText).accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            if !isCrowded { SpanButton(settings: model.settings) }
            if !model.isPaired {
                Button("Pair an iPhone…") { model.showSettings(.iPhone) }.buttonStyle(SlimPill()).fixedSize()
            } else {
                if client.canCancel { SlimCancel(client: client, isProminent: false).fixedSize() }
                switch offered {
                case .none: EmptyView()
                case .review:
                    Button("Review bolus") { client.beginReview() }.buttonStyle(SlimPill()).fixedSize()
                        .held(for: client.sent?.id)
                case .bolus, .goOn:
                    Button {
                        client.beginBolus()
                    } label: {
                        Label {
                            Text("Bolus")
                        } icon: {
                            StatusFigure.bolus.symbol
                        }
                    }
                    // It takes the place of Cancel once a bolus ends.
                    .buttonStyle(SlimPill()).fixedSize().disabled(client.startBlock != nil).held(for: client.sent?.id)
                }
            }
        }
    }
}

/// The chart's hours: a click shows the next.
private struct SpanButton: View {
    let settings: MacSettings

    var body: some View {
        Button {
            settings.nextChartHours()
        } label: {
            Label("\(settings.chartHours) h", systemImage: "chart.xyaxis.line")
        }
        .buttonStyle(SlimPill(color: .secondary)).fixedSize().help("Hours on the chart")
        .accessibilityLabel("Chart: \(settings.chartHours) hours")
    }
}

// MARK: A bolus

/// The amount, what has to be asked about it, then the fixed dose and its Confirm: a screen each.
private struct SlimBolus: View {
    let client: RemoteClient
    @State private var typed = ""
    @State private var isAsking = false

    var body: some View {
        if let dose = client.armed {
            SlimConfirm(client: client, dose: dose) {
                isAsking = false
                client.disarm()
                client.edit { draft, _ in draft.askAgain() }
            }
        } else if let draft = client.draft {
            let state = EntryState(client: client, draft: draft, typed: typed)
            if isAsking, let question = state.question {
                SlimQuestion(client: client, question: question) { isAsking = false }
            } else {
                SlimEntry(client: client, state: state, typed: $typed) {
                    // With nothing to ask, on to the dose.
                    isAsking = state.question != nil
                    if !isAsking { client.arm() }
                }
                // Back here with nothing to ask any more: the next question waits for Review again.
                .onAppear { isAsking = false }
            }
        }
    }
}

private struct SlimEntry: View {
    let client: RemoteClient
    let state: EntryState
    @Binding var typed: String
    let review: () -> Void

    private var facts: ClientFacts { client.facts }
    private var draft: DoseDraft { state.draft }
    private var inGrams: Bool { draft.isInGrams(facts) }
    private var color: Color { inGrams ? AppTheme.carbs : AppTheme.insulin }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Button(draft.mode == .units ? "Units" : facts.carbsOff ? "Food" : "Carbs") {
                    client.edit { draft, _ in draft.setMode(draft.mode == .units ? .carbs : .units) }
                }
                .buttonStyle(SlimPill()).help("Switch between units and the calculator")
                Spacer()
                CloseButton { client.endBolus() }
            }
            .overlay { SlimGlucose(client: client, size: 17) }
            HStack(spacing: 6) {
                step(up: false, coarse: true)
                step(up: false, coarse: false)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    AmountField(client: client, draft: draft, typed: $typed, size: 28, isTight: true)
                    Text(inGrams ? "g" : "U").font(.system(size: 18, weight: .bold, design: .rounded))
                }
                .foregroundStyle(color).frame(maxWidth: .infinity)
                step(up: true, coarse: false)
                step(up: true, coarse: true)
            }
            .frame(height: 42)
            words.lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                if client.canCancel { SlimCancel(client: client) }
                Button("Review", action: review).buttonStyle(SlimPill(isProminent: true))
                    // Nothing is sent before Confirm, so Return may press it.
                    .keyboardShortcut(.defaultAction).disabled(!state.isReady && state.question == nil).held(for: 0)
            }
        }
    }

    private var coarse: CoarseStep {
        inGrams
            ? CoarseStep(step: client.config?.carbStepGrams ?? 1, about: 10)
            : CoarseStep(step: client.config?.unitsStepMilliunits ?? ClientFacts.stepMilliunits, about: 1000)
    }

    /// What the larger step says it adds.
    private var coarseLabel: String {
        inGrams ? "\(coarse.total)" : String(format: "%g", Double(coarse.total) / 1000)
    }

    private func step(up: Bool, coarse isCoarse: Bool) -> some View {
        Button {
            client.edit { draft, facts in
                for _ in 0..<(isCoarse ? coarse.count : 1) { draft.step(up: up, facts) }
            }
            typed = client.draft?.typedText(facts) ?? ""
        } label: {
            Text((up ? "+" : "−") + (isCoarse ? coarseLabel : ""))
                .font((isCoarse ? Font.callout : .title2).weight(.bold)).foregroundStyle(AppTheme.insulin)
                .frame(width: 36, height: 36).background(AppTheme.insulin.opacity(0.18), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain).buttonRepeatBehavior(isCoarse ? .disabled : .enabled)
        .accessibilityLabel(
            (up ? "More" : "Less") + (isCoarse ? ", \(coarseLabel) \(inGrams ? "grams" : "units")" : ""))
    }

    /// The dose it comes to and what is asked next, or why there is none.
    @ViewBuilder private var words: some View {
        let noPumpScreen = BolusWords.noPumpScreen(client)
        if let wrong = draft.typedNote(typed, facts) ?? client.startBlock?.text(noPumpScreen: noPumpScreen)
            ?? draft.problem(facts).map(BolusWords.problem)
        {
            Text(wrong).font(.callout).foregroundStyle(.orange)
        } else if draft.isOverLimit(facts) {
            Text("Over the limit of \(formatUnits(Double(facts.dialMaxMilliunits) / 1000))").font(.callout)
                .foregroundStyle(.orange)
        } else if draft.typedText(facts).isEmpty, client.sent?.isUnresolved == true {
            // One that may have gone in is said before the next.
            Text(BolusWords.unresolved(noPumpScreen: noPumpScreen)).font(.callout).foregroundStyle(.orange)
        } else if let question = state.question {
            Text(doses(question)).font(.callout.weight(.semibold))
                + Text("  \(asks(question))").font(.callout).foregroundStyle(AppTheme.high)
        } else if draft.mode == .carbs, let dose = draft.dose(facts), dose > 0 || !draft.typedText(facts).isEmpty {
            Text(formatUnits(Double(dose) / 1000)).font(.callout.weight(.semibold))
                + Text(draft.message(facts).map { "  \($0)" } ?? "").font(.callout).foregroundStyle(.secondary)
        } else {
            Text("Type the amount, or use − and +").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func doses(_ question: DoseDraft.Question) -> String {
        let (first, second) = SlimQuestion.doses(question)
        return [first, second].compactMap { $0.map { formatUnits(Double($0) / 1000) } }.joined(separator: " or ")
    }

    private func asks(_ question: DoseDraft.Question) -> String {
        if case .staleReading = question { return "Old reading asked next" }
        return "Correction asked next"
    }
}

/// The larger step: as many of the phone's own as come to about what the Live Activity's adds, and always more than one.
/// It says what it adds, which a step that doesn't divide it makes another amount.
struct CoarseStep {
    let count: Int
    let total: Int

    init(step: Int, about: Int) {
        let step = max(1, step)
        count = max(2, (about + step - 1) / step)
        total = count * step
    }
}

/// The answers side by side, each the dose it leads to.
struct SlimQuestion: View {
    let client: RemoteClient
    let question: DoseDraft.Question
    let back: () -> Void

    static func doses(_ question: DoseDraft.Question) -> (Int?, Int?) {
        switch question {
        case .staleReading(let include, let without): return (include, without)
        case .correction(_, let with, let without): return (with, without)
        }
    }

    var body: some View {
        let facts = client.facts
        let carbsOnly = facts.carbsOff ? "No correction" : "Carbs only"
        let (first, second) = Self.doses(question)
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let reading = facts.glucose?.value.mgdl {
                    Text("\(reading) mg/dL").font(.headline)
                        .foregroundStyle(AppTheme.glucoseColor(reading, stale: facts.glucoseIsStale))
                }
                Text(BolusWords.why(question, facts) ?? "").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                CloseButton { client.endBolus() }
            }
            .lineLimit(1)
            Text(BolusWords.title(question)).font(.title3.weight(.semibold))
            HStack(spacing: 8) {
                switch question {
                case .staleReading:
                    choice("Include it", first, yes: true)
                    choice(carbsOnly, second, yes: false)
                case .correction(let above, _, _):
                    choice(above ? "Add correction" : "Reduce", first, yes: true)
                    choice(above ? carbsOnly : "Don't reduce", second, yes: false)
                }
            }
            // It comes up under the click that led here.
            .held(for: question)
            Button("Back", action: back).buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func choice(_ title: String, _ milliunits: Int?, yes: Bool) -> some View {
        let over = (milliunits ?? 0) > client.facts.dialMaxMilliunits
        return Button {
            client.edit { draft, facts in _ = draft.answer(question, yes: yes, facts) }
            // On to the dose, unless there is more to ask.
            client.arm()
        } label: {
            VStack(spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(over ? "Over limit" : milliunits.map { formatUnits(Double($0) / 1000) } ?? "--")
                    .font(.system(.title2, design: .rounded).weight(.bold))
            }
            .foregroundStyle(yes ? .white : .primary).frame(maxWidth: .infinity).frame(height: 50)
            .background(yes ? AppTheme.insulin : .secondary.opacity(0.25), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(over)
    }
}

/// The dose as it will be sent, how long it can be, and the one button that sends it.
private struct SlimConfirm: View {
    let client: RemoteClient
    let dose: ArmedDose
    let change: () -> Void

    var body: some View {
        let choices = !dose.extendChoices(client.facts).isEmpty
        let left = client.confirmSecondsLeft
        VStack(spacing: 3) {
            HStack {
                Button("Change", action: change).buttonStyle(.plain).font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%d:%02d", left / 60, left % 60)).font(.callout).monospacedDigit()
                    .foregroundStyle(.secondary).accessibilityLabel("\(left) seconds to confirm")
                CloseButton { client.endBolus() }
            }
            .overlay { if choices { amount(24) } }
            if !choices { amount(34) }
            Text(BolusWords.parts(dose).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
            if choices {
                ExtendView(client: client, dose: dose, isRow: true).controlSize(.small)
                if let part = dose.extended {
                    Text(ExtendView.words(part)).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
            if let warning {
                Text(warning).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center).lineLimit(2)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if client.canCancel { SlimCancel(client: client) }
                ConfirmButton(client: client, dose: dose)
                    .buttonStyle(SlimPill(color: BolusColor.go, isProminent: true))
            }
        }
    }

    private func amount(_ size: CGFloat) -> some View {
        Text(formatUnits(Double(dose.milliunits) / 1000)).font(.system(size: size, weight: .bold, design: .rounded))
            .foregroundStyle(AppTheme.insulin)
    }

    /// Why it can't go, else what the user went on from, else a last bolus that may have gone in.
    private var warning: String? {
        let noPumpScreen = BolusWords.noPumpScreen(client)
        if let block = client.armBlock { return BolusWords.block(block, noPumpScreen: noPumpScreen) }
        if !dose.confirmed.isEmpty {
            return "You chose to go on: \(dose.confirmed.map(BolusWords.asked).joined(separator: ", "))"
        }
        return client.sent?.isUnresolved == true ? BolusWords.unresolved(noPumpScreen: noPumpScreen) : nil
    }
}

/// The phone asks something about the dose just sent: going on fixes the same one to confirm again.
private struct SlimAsked: View {
    let client: RemoteClient
    let sent: SentBolus

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Not sent yet").font(.headline).foregroundStyle(.orange)
                Spacer()
                CloseButton { client.forgetSettled() }
            }
            Text(sent.message ?? "The iPhone asks you to confirm this bolus.").font(.callout)
                .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                if client.canCancel { SlimCancel(client: client) }
                Button(sent.requestedMilliunits.map { "Go on: \(formatUnits(Double($0) / 1000))" } ?? "Go on") {
                    client.goOn()
                }
                .buttonStyle(SlimPill(color: BolusColor.go, isProminent: true)).held(for: sent.id)
            }
            Button("New bolus") { client.beginBolus() }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
                .disabled(client.startBlock != nil)
        }
    }
}

/// This Mac's bolus: where it stands, with Cancel for as long as it may go on.
private struct SlimResult: View {
    let model: MacModel
    let sent: SentBolus
    private var client: RemoteClient { model.client }

    var body: some View {
        let result = BolusWords.result(sent, client.facts, noPumpScreen: BolusWords.noPumpScreen(client))
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            Text(result.headline).font(.title2.weight(.bold)).foregroundStyle(result.tone.color)
            if let detail = result.detail {
                Text(detail).font(.callout).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.8)
            }
            if let note = BolusWords.cancelNote(client) ?? (model.isLinked ? nil : model.linkText) {
                Text(note).font(.callout.weight(.medium)).foregroundStyle(.orange).multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.8).layoutPriority(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if client.canCancel { SlimCancel(client: client) }
                if !sent.isGoing {
                    Group {
                        if client.reviewOffered {
                            Button("Review bolus") { client.beginReview() }
                        } else {
                            Button("Done") { model.closeResult() }
                        }
                    }
                    .buttonStyle(SlimPill(isProminent: true)).held(for: sent.isGoing)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) { CloseButton { model.closeResult() } }
    }
}

/// An outcome nobody knows, on a pump with no screen: what was sent beside what the pump shows, and clearing it.
private struct SlimReview: View {
    let client: RemoteClient
    let review: OutcomeReview

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                CloseButton { client.endReview() }
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                if client.canCancel { SlimCancel(client: client) }
                switch review.stage {
                case .shown where review.canClear(client.facts):
                    Button("Clear, allow a bolus") { client.clearReviewed() }
                        .buttonStyle(SlimPill(color: BolusColor.clear, isProminent: true))
                        // It comes up where the click that asked for this review was.
                        .held(for: review.stage)
                case .shown, .noAnswer:
                    if client.reviewOffered {
                        Button("Read again") { client.beginReview() }.buttonStyle(SlimPill(isProminent: true))
                    }
                default: EmptyView()
                }
            }
        }
    }

    private var title: String {
        switch review.stage {
        case .shown(let shown), .clearing(let shown):
            return shown.outcomes.count > 1
                ? "\(shown.outcomes.count) boluses: outcome unknown" : "Last bolus: outcome unknown"
        default: return "Review the last bolus"
        }
    }

    @ViewBuilder private var content: some View {
        switch review.stage {
        case .reading: ProgressView("Reading the pump").controlSize(.small)
        case .clearing: ProgressView("Clearing").controlSize(.small)
        case .shown(let shown):
            VStack(spacing: 3) {
                ScrollView {
                    VStack(spacing: 2) {
                        // By position: two boluses of one size and age read the same.
                        ForEach(Array(BolusWords.review(shown, client.facts).enumerated()), id: \.offset) { _, line in
                            Text(line).font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize).scrollIndicators(.visible)
                Text(
                    review.canClear(client.facts)
                        ? "Clear it only if you know what was delivered." : "This reading is too old to clear from."
                )
                .font(.caption).foregroundStyle(.orange)
            }
        case .none(let problem): Text(BolusWords.problem(problem)).multilineTextAlignment(.center)
        case .answered(let result): Text(BolusWords.cleared(result)).multilineTextAlignment(.center)
        // A clear may have gone through with only its answer lost.
        case .noAnswer: Text("No answer from the iPhone").multilineTextAlignment(.center)
        }
    }
}

// MARK: The other tabs

/// One alert at a time, the most serious first, with what the phone offers on it.
private struct SlimAlerts: View {
    let model: MacModel
    @State private var shown: String?
    private var client: RemoteClient { model.client }

    var body: some View {
        let alerts = BolusWords.bySeverity(client.alerts.items)
        let index = alerts.firstIndex { $0.id == shown } ?? 0
        VStack(alignment: .leading, spacing: 4) {
            if alerts.isEmpty {
                HStack {
                    Spacer()
                    CloseButton { model.closeAlerts() }
                }
                Text("No alerts").font(.title3).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let alert = alerts[index]
                HStack(alignment: .firstTextBaseline) {
                    Label(alert.title, systemImage: alert.severity.symbol).font(.headline)
                        .foregroundStyle(alert.severity.color).lineLimit(2).minimumScaleFactor(0.8)
                    Spacer()
                    if alerts.count > 1 {
                        Text("\(index + 1) of \(alerts.count)").font(.caption).foregroundStyle(.secondary)
                    }
                    CloseButton { model.closeAlerts() }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(alert.body)
                        if !client.contact.isLive(now: client.now) {
                            Text("From before the iPhone went quiet").foregroundStyle(.secondary)
                        }
                        if alert.actions.contains(.bolus), let block = client.startBlock {
                            Text(block.text(noPumpScreen: BolusWords.noPumpScreen(client))).foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                HStack(spacing: 8) {
                    AlertButtons(model: model, alert: alert, isSlim: true)
                    AlertNote(client: client, alert: alert)
                    Spacer(minLength: 0)
                    if alerts.count > 1 {
                        Button("Next") { shown = alerts[(index + 1) % alerts.count].id }
                            .buttonStyle(SlimPill(color: .secondary))
                    }
                }
            }
        }
        // The last one answered: back to the glucose.
        .onChange(of: client.alerts.items.isEmpty) { _, isEmpty in if isEmpty { model.closeAlerts() } }
    }
}

private struct SlimChart: View {
    let model: MacModel

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                SpanButton(settings: model.settings)
                // The phone keeps a chart this long for its remotes.
                if model.settings.chartHours == 24 {
                    Text("The iPhone sends about the last 12 hours.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                PanelMenu(model: model)
                CloseButton { model.tab = .now }
            }
            GlucoseChart(client: model.client, hours: model.settings.chartHours)
        }
    }
}

private struct SlimDetails: View {
    let model: MacModel

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("Details").font(.headline)
                Spacer()
                PanelMenu(model: model)
                CloseButton { model.tab = .now }
            }
            DetailsView(model: model).padding(.horizontal, -10)
        }
    }
}
