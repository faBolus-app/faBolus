import MacContent
import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// The iPhone's Live Activity as macOS draws it from the menu bar: its 371-point card at 292 points. Every size on the
/// slim panel is the Live Activity's own, brought to that scale.
private enum LiveActivitySize {
    static let scale: CGFloat = 292 / 371
    static func points(_ size: CGFloat) -> CGFloat { size * scale }
}

extension Font {
    /// The iPhone's text styles, by their sizes there.
    fileprivate enum PhoneStyle: CGFloat {
        case caption2 = 11, caption = 12, subheadline = 15, headline = 17, title3 = 20, title2 = 22
    }

    fileprivate static func phone(_ style: PhoneStyle, _ weight: Weight = .regular, _ design: Design = .default) -> Font
    {
        .system(size: LiveActivitySize.points(style.rawValue), weight: weight, design: design)
    }

    fileprivate static func phone(size: CGFloat) -> Font {
        .system(size: LiveActivitySize.points(size), weight: .bold, design: .rounded)
    }
}

/// The small panel, the size and the look of the iPhone's Live Activity: one card, whose screens take each other's place.
/// It has everything the full-size one has, and sends through the same client and the same Confirm.
struct SlimView: View {
    static let size = CGSize(width: 292, height: 124)
    static let radius: CGFloat = 24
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
        content().padding(.horizontal, 10).padding(.vertical, 8).frame(width: size.width, height: size.height)
            // White, or near black, as the Live Activity: the panel's own material is grey.
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.92))
    }
}

/// The Live Activity's buttons: a capsule, filled across the card for a step's one way on, tinted otherwise.
struct SlimPill: ButtonStyle {
    var color = AppTheme.insulin
    /// The words', where they aren't the tint's.
    var text: Color?
    var isProminent = false
    /// The chart's hours, a little smaller than the rest.
    var isSmall = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.phone(isProminent ? .subheadline : isSmall ? .caption2 : .caption, .semibold)).lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(isEnabled ? (isProminent ? .white : text ?? color) : .secondary)
            .padding(.horizontal, isSmall ? 6 : 8)
            .frame(maxWidth: isProminent ? .infinity : nil, minHeight: isProminent ? 27 : 20)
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
            Image(systemName: "xmark").font(.phone(.caption, .bold)).foregroundStyle(.secondary)
                .frame(width: 21, height: 21).background(.secondary.opacity(0.15), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).accessibilityLabel("Close")
    }
}

/// Never gated, and never asked about.
private struct SlimCancel: View {
    let client: RemoteClient
    var isProminent = true

    var body: some View {
        CancelAction(client: client)
            .buttonStyle(SlimPill(color: isProminent ? BolusColor.cancel : .red, isProminent: isProminent))
    }
}

private struct SlimGlucose: View {
    let client: RemoteClient
    /// On the iPhone.
    let size: CGFloat

    var body: some View {
        let content = MenuBarContent(
            [.glucose, .trend], snapshot: client.facts.snapshot(), now: client.now.date, ageBeside: true)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            ForEach(Array(content.pieces.enumerated()), id: \.offset) { index, piece in
                Group {
                    if index == 0 {
                        Text(piece.text).font(.phone(size: size))
                    } else {
                        GlucoseArrow(
                            piece.text, size: LiveActivitySize.points(20), beside: LiveActivitySize.points(size))
                    }
                }
                .foregroundStyle(piece.tone.color)
            }
        }
        .lineLimit(1).accessibilityElement(children: .ignore).accessibilityLabel(content.spoken)
    }
}

// MARK: The first screen

/// Where the text over the chart is, so the chart can fade behind it.
private struct TextOverChart: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    fileprivate func overChart() -> some View { anchorPreference(key: TextOverChart.self, value: .bounds) { [$0] } }
}

/// Glucose over its chart, what the pump has, and the way to a bolus or to stop one.
private struct SlimHome: View {
    let model: MacModel
    private var client: RemoteClient { model.client }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    SlimGlucose(client: client, size: 34).overChart()
                    Text(age).font(.phone(.caption2)).foregroundStyle(
                        client.facts.glucoseIsStale ? .orange : .secondary
                    )
                    .overChart()
                }
                Spacer()
                value(.reservoir, "Reservoir", nil).font(.phone(size: 15)).padding(.top, 2).overChart()
            }
            // Across the whole card, so neither is cut short.
            if let going, !isLong {
                Label {
                    Text(going)
                } icon: {
                    StatusFigure.bolus.symbol
                }
                .font(.phone(.caption, .semibold)).foregroundStyle(goingColor)
                .lineLimit(1).minimumScaleFactor(0.8).overChart()
            }
            // Said only when something is wrong or there can't be a bolus; the Live Activity has nothing here.
            if let status, !isLong {
                Text(status).font(.phone(.caption2)).foregroundStyle(model.isLinked ? .secondary : Color.orange)
                    .lineLimit(1).minimumScaleFactor(0.8).help(status).overChart()
            }
            if let going, isLong {
                // What has to be read about a bolus takes the chart's place.
                Text(going).font(.phone(.caption, .medium)).foregroundStyle(goingColor).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                value(.iob, "Active insulin", StatusFigure.activeInsulin.symbol).overChart()
                value(.battery, "Pump battery", Image(systemName: "battery.75percent")).overChart()
                value(.lastBolus, "Last bolus", StatusFigure.bolus.symbol).overChart()
            }
            .font(.phone(.caption2, .semibold)).padding(.bottom, 4)
            bottom.frame(height: 21)
        }
        .padding(.horizontal, -0.5).padding(.vertical, 1.5)
        .backgroundPreferenceValue(TextOverChart.self) { frames in
            GeometryReader { space in
                if !isLong {
                    GlucoseChart(client: client, hours: model.settings.chartHours, isCard: true)
                        .padding(.top, 24).padding(.bottom, 24)
                        .mask { fading(frames, space) }
                }
            }
        }
        .opacity(client.facts.glucoseIsStale ? 0.7 : 1)
    }

    /// Three quarters gone, softly, around each piece of text, as on the iPhone: a low there still shows.
    private func fading(_ frames: [Anchor<CGRect>], _ space: GeometryProxy) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
            ForEach(frames.indices, id: \.self) { index in
                let frame = space[frames[index]].insetBy(dx: -2, dy: -2)
                RoundedRectangle(cornerRadius: 5).frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
            .opacity(0.75).blur(radius: 3).blendMode(.destinationOut)
        }
        .compositingGroup()
    }

    private var topAlert: AlertItem? { BolusWords.topAlert(client.alerts.items) }

    /// "4 minutes ago", as the Live Activity has it.
    private var age: String {
        guard let reading = client.status?.payload.glucose, let status = client.status else { return "No reading" }
        let minutes = max(0, status.age(reading, now: client.now)) / 60
        let (count, unit) =
            minutes < 60 ? (minutes, "minute") : minutes < 1440 ? (minutes / 60, "hour") : (minutes / 1440, "day")
        return "\(count) \(unit)\(count == 1 ? "" : "s") ago" + (reading.value.backup ? " · backup CGM" : "")
    }

    /// A bolus going, from anywhere, after how its cancel is doing: that it didn't work must never be cut short.
    private var going: String? {
        let isGoing = client.sent?.isGoing == true || client.status?.payload.activeBolus != nil
        let parts = [BolusWords.cancelNote(client), isGoing ? BolusWords.line(client)?.text : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce("") { $0 + ($0.isEmpty ? "" : $0.last == "." ? " " : " · ") + $1 }
    }

    private var isLong: Bool { (going?.count ?? 0) > 44 }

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

    /// As in the menu bar: one past its time is "--". How long ago the last bolus was is in its tip.
    private func value(_ value: MenuBarValue, _ name: String, _ symbol: Image?) -> some View {
        let piece = MenuBarContent([value], snapshot: client.facts.snapshot(), now: client.now.date).pieces[0]
        let last = client.status?.payload.lastBolusMilliunits.map { formatUnits(Double($0.value) / 1000) }
        return HStack(spacing: 6) {
            if let symbol { symbol }
            Text(value == .lastBolus ? last ?? piece.text : piece.text).monospacedDigit()
        }
        .lineLimit(1).foregroundStyle(piece.tone == .old ? .secondary : .primary)
        .help(value == .lastBolus ? piece.spoken : name)
        .accessibilityElement(children: .ignore).accessibilityLabel(piece.spoken)
    }

    private var bottom: some View {
        let offered = BolusButtons.offered(client)
        // Two buttons about a bolus take the chart button's room.
        let isCrowded = client.canCancel && offered != .none
        return HStack(spacing: 6) {
            if let topAlert {
                Button {
                    model.tab = .alerts
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: topAlert.severity.symbol)
                        Text(topAlert.title)
                        if client.alerts.items.count > 1 {
                            Text("+\(client.alerts.items.count - 1)").foregroundStyle(.secondary)
                        }
                    }
                    .font(.phone(.caption2, .semibold)).foregroundStyle(topAlert.severity.color)
                    .lineLimit(1).minimumScaleFactor(0.8).contentShape(.rect)
                }
                .buttonStyle(.plain).help(topAlert.body)
            }
            Spacer(minLength: 0)
            PanelMenu(model: model, isPill: true).menuStyle(.button).buttonStyle(.plain)
                .font(.phone(.caption, .semibold)).foregroundStyle(.secondary)
            if !isCrowded { SpanButton(settings: model.settings) }
            if !model.isPaired {
                Button("Pair an iPhone…") { model.showSettings(.iPhone) }.buttonStyle(SlimPill()).fixedSize()
            } else {
                if client.canCancel { SlimCancel(client: client, isProminent: false).fixedSize() }
                switch offered {
                case .none: EmptyView()
                case .review:
                    Button("Review bolus") { client.beginReview() }.buttonStyle(SlimPill(text: .primary)).fixedSize()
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
                    .buttonStyle(SlimPill(text: .primary)).fixedSize().disabled(client.startBlock != nil)
                    .held(for: client.sent?.id)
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
        .buttonStyle(SlimPill(color: .secondary, isSmall: true)).fixedSize().help("Hours on the chart")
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
        VStack(spacing: 2) {
            HStack {
                Button(draft.mode == .units ? "Units" : facts.carbsOff ? "Food" : "Carbs") {
                    client.edit { draft, _ in draft.setMode(draft.mode == .units ? .carbs : .units) }
                }
                .buttonStyle(SlimPill()).help("Switch between units and the calculator")
                Spacer()
                CloseButton { client.endBolus() }
            }
            .overlay { SlimGlucose(client: client, size: 17) }
            HStack(spacing: 5) {
                step(up: false, coarse: true)
                step(up: false, coarse: false)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    AmountField(client: client, draft: draft, typed: $typed, size: 22, isTight: true)
                    Text(inGrams ? "g" : "U").font(.phone(size: 20))
                }
                .foregroundStyle(color).frame(maxWidth: .infinity)
                step(up: true, coarse: false)
                step(up: true, coarse: true)
            }
            .frame(height: 34)
            words.lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.center)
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
                .font(.phone(isCoarse ? .caption : .title3, .bold)).foregroundStyle(AppTheme.insulin)
                .frame(width: 31, height: 31).background(AppTheme.insulin.opacity(0.18), in: .circle)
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
            Text(wrong).font(.phone(.caption)).foregroundStyle(.orange)
        } else if draft.isOverLimit(facts) {
            Text("Over the limit of \(formatUnits(Double(facts.dialMaxMilliunits) / 1000))").font(.phone(.caption))
                .foregroundStyle(.orange)
        } else if draft.typedText(facts).isEmpty, client.sent?.isUnresolved == true {
            // One that may have gone in is said before the next.
            Text(BolusWords.unresolved(noPumpScreen: noPumpScreen)).font(.phone(.caption)).foregroundStyle(.orange)
        } else if let question = state.question {
            Text(doses(question)).font(.phone(.caption, .semibold))
                + Text("  \(asks(question))").font(.phone(.caption)).foregroundStyle(AppTheme.high)
        } else if draft.mode == .carbs, let dose = draft.dose(facts), dose > 0 || !draft.typedText(facts).isEmpty {
            Text(formatUnits(Double(dose) / 1000)).font(.phone(.caption, .semibold))
                + Text(draft.message(facts).map { "  \($0)" } ?? "").font(.phone(.caption)).foregroundStyle(.secondary)
        } else {
            Text("Type the amount, or use − and +").font(.phone(.caption)).foregroundStyle(.secondary)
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
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let reading = facts.glucose?.value.mgdl {
                    Text("\(reading) mg/dL").font(.phone(.subheadline, .bold))
                        .foregroundStyle(AppTheme.glucoseColor(reading, stale: facts.glucoseIsStale))
                }
                Text(BolusWords.why(question, facts) ?? "").font(.phone(.caption)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                CloseButton { client.endBolus() }
            }
            .lineLimit(1)
            Text(BolusWords.title(question)).font(.phone(.headline, .semibold))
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
            Button("Back", action: back).buttonStyle(.plain).font(.phone(.caption)).foregroundStyle(.secondary)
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
                Text(title).font(.phone(.caption, .semibold))
                Text(over ? "Over limit" : milliunits.map { formatUnits(Double($0) / 1000) } ?? "--")
                    .font(.phone(.title3, .bold, .rounded))
            }
            .foregroundStyle(yes ? .white : .primary).frame(maxWidth: .infinity).frame(height: 40)
            .background(yes ? AppTheme.insulin : .secondary.opacity(0.25), in: .rect(cornerRadius: 9))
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
        // With more than the dose to say, the dose goes up beside the time.
        let isFull = choices || warning != nil
        VStack(spacing: 2) {
            HStack {
                Button("Change", action: change).buttonStyle(.plain).font(.phone(.caption, .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%d:%02d", left / 60, left % 60)).font(.phone(.caption)).monospacedDigit()
                    .foregroundStyle(.secondary).accessibilityLabel("\(left) seconds to confirm")
                CloseButton { client.endBolus() }
            }
            .overlay { if isFull { amount(26) } }
            // It fits as it is; what doesn't scrolls rather than lose a line of what is being confirmed.
            GeometryReader { space in
                ScrollView {
                    VStack(spacing: 2) {
                        if !isFull { amount(34) }
                        Text(BolusWords.parts(dose).joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if choices {
                            ExtendView(client: client, dose: dose, isRow: true).controlSize(.mini)
                            if let part = dose.extended { Text(ExtendView.words(part)).fontWeight(.semibold) }
                        }
                        if let warning { Text(warning).foregroundStyle(.orange).multilineTextAlignment(.center) }
                    }
                    .font(.phone(.caption)).frame(maxWidth: .infinity, minHeight: space.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            HStack(spacing: 6) {
                if client.canCancel { SlimCancel(client: client) }
                ConfirmButton(client: client, dose: dose)
                    .buttonStyle(SlimPill(color: BolusColor.go, isProminent: true))
            }
        }
    }

    private func amount(_ size: CGFloat) -> some View {
        Text(formatUnits(Double(dose.milliunits) / 1000)).font(.phone(size: size))
            .foregroundStyle(AppTheme.insulin)
    }

    /// Why it can't go, else what the user went on from, else a last bolus that may have gone in.
    private var warning: String? {
        let noPumpScreen = BolusWords.noPumpScreen(client)
        if let block = client.armBlock { return BolusWords.block(block, noPumpScreen: noPumpScreen) }
        if !dose.confirmed.isEmpty { return BolusWords.wentOn(dose.confirmed) }
        return client.sent?.isUnresolved == true ? BolusWords.unresolved(noPumpScreen: noPumpScreen) : nil
    }
}

/// The phone asks something about the dose just sent: going on fixes the same one to confirm again.
private struct SlimAsked: View {
    let client: RemoteClient
    let sent: SentBolus

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Not sent yet").font(.phone(.headline, .semibold)).foregroundStyle(.orange)
                Spacer()
                CloseButton { client.forgetSettled() }
            }
            Text(sent.message ?? "The iPhone asks you to confirm this bolus.").font(.phone(.caption))
                .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                if client.canCancel { SlimCancel(client: client) }
                Button(sent.requestedMilliunits.map { "Go on: \(formatUnits(Double($0) / 1000))" } ?? "Go on") {
                    client.goOn()
                }
                .buttonStyle(SlimPill(color: BolusColor.go, isProminent: true)).held(for: sent.id)
            }
            Button("New bolus") { client.beginBolus() }.buttonStyle(.plain).font(.phone(.caption)).foregroundStyle(
                .secondary
            )
            .disabled(client.startBlock != nil)
        }
    }
}

/// This Mac's bolus: where it stands, with Cancel for as long as it may go on.
private struct SlimResult: View {
    let model: MacModel
    let sent: SentBolus
    private var client: RemoteClient { model.client }

    /// What is wrong with its cancel or with the link; that a cancel is on its way is on its button.
    private var note: String? {
        if !BolusWords.isCancelling(client), let note = BolusWords.cancelNote(client) { return note }
        return model.isLinked ? nil : model.linkText
    }

    var body: some View {
        let result = BolusWords.result(sent, client.facts, noPumpScreen: BolusWords.noPumpScreen(client))
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            Text(result.headline).font(.phone(.title2, .bold)).foregroundStyle(result.tone.color)
            if let detail = result.detail {
                Text(detail).font(.phone(detail.count > 40 ? .caption : .subheadline)).multilineTextAlignment(.center)
                    .lineLimit(3).minimumScaleFactor(0.8)
            }
            if let note {
                Text(note).font(.phone(.caption, .medium)).foregroundStyle(.orange).multilineTextAlignment(.center)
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
                Text(title).font(.phone(.subheadline, .semibold))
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

    /// More lines than there is room for.
    private func isMore(_ shown: UnknownReviewPayload.Review) -> Bool {
        BolusWords.review(shown, client.facts).count > 3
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
                            Text(line).font(.phone(.caption))
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize).scrollIndicators(.visible)
                Text(
                    review.canClear(client.facts)
                        ? "\(isMore(shown) ? "Scroll for all. " : "")Clear it only if you know what was delivered."
                        : "This reading is too old to clear from."
                )
                .font(.phone(.caption2)).foregroundStyle(.orange)
            }
        case .none(let problem):
            Text(BolusWords.problem(problem)).multilineTextAlignment(.center).font(.phone(.subheadline))
        case .answered(let result): Text(BolusWords.cleared(result)).multilineTextAlignment(.center)
        // A clear may have gone through with only its answer lost.
        case .noAnswer: Text("No answer from the iPhone").font(.phone(.subheadline))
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
                Text("No alerts").font(.phone(.title3)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let alert = alerts[index]
                HStack(alignment: .firstTextBaseline) {
                    Label(alert.title, systemImage: alert.severity.symbol).font(.phone(.headline, .semibold))
                        .foregroundStyle(alert.severity.color).lineLimit(2).minimumScaleFactor(0.8)
                    Spacer()
                    if alerts.count > 1 {
                        Text("\(index + 1) of \(alerts.count)").font(.phone(.caption2)).foregroundStyle(.secondary)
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
                    .font(.phone(.caption)).frame(maxWidth: .infinity, alignment: .leading)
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
                    Text("The iPhone sends about the last 12 hours.").font(.phone(.caption2)).foregroundStyle(
                        .secondary)
                }
                Spacer()
                PanelMenu(model: model).menuStyle(.borderlessButton)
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
                Text("Details").font(.phone(.headline, .semibold))
                Spacer()
                PanelMenu(model: model).menuStyle(.borderlessButton)
                CloseButton { model.tab = .now }
            }
            let rows = DetailRow.rows(
                model.settings.details, facts: model.client.facts, alerts: model.client.alerts.items.count,
                appVersion: MacModel.version)
            ScrollView {
                VStack(spacing: 3) {
                    if rows.isEmpty { Text("Choose rows in Settings.").foregroundStyle(.secondary) }
                    ForEach(rows) { row in
                        HStack {
                            Text(row.label).foregroundStyle(.secondary)
                            Spacer()
                            Text(row.isOld ? "\(row.value) (old)" : row.value).fontWeight(.semibold)
                                .foregroundStyle(row.isOld ? .secondary : .primary)
                        }
                        .accessibilityElement(children: .combine)
                        Divider()
                    }
                }
                .font(.phone(.caption))
            }
        }
    }
}
