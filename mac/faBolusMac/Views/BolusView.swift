import MacContent
import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// A bolus from this Mac: the amount, whatever has to be asked about it, then the fixed dose and its Confirm. Everything
/// about the dose is `RemoteClient`'s, by the phone's own rules; the phone works it out again and decides.
struct BolusView: View {
    let client: RemoteClient

    var body: some View {
        VStack(spacing: 12) {
            BolusHeader(title: client.armed == nil ? "Bolus" : "Confirm", client: client) { back() }
            // A bolus from anywhere can still be stopped while another is being entered, and one that may have gone in
            // is said before the next.
            if client.canCancel || client.sent?.isUnresolved == true { BolusUnderWay(client: client) }
            if let dose = client.armed {
                ConfirmView(client: client, dose: dose)
            } else if let draft = client.draft {
                EntryView(client: client, draft: draft)
            }
        }
        .padding(16)
    }

    /// From the dose to its entry, asked again; from the entry to the panel.
    private func back() {
        guard client.armed != nil else { return client.endBolus() }
        client.disarm()
        client.edit { draft, _ in draft.askAgain() }
    }
}

/// The way back, what the screen is, and what a dose is judged by beside it.
private struct BolusHeader: View {
    let title: String
    let client: RemoteClient
    let back: () -> Void

    var body: some View {
        let values = MenuBarContent(
            [.glucose, .trend, .iob], snapshot: client.facts.snapshot(), now: client.now.date)
        HStack {
            Button(action: back) { Label("Back", systemImage: "chevron.left") }.buttonStyle(.borderless)
            Spacer()
            Text(title).font(.headline)
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(values.pieces.dropLast().map(\.text).joined(separator: " "))
                Text("\(values.pieces.last?.text ?? "--") active").foregroundStyle(.secondary)
            }
            .font(.caption).monospacedDigit().accessibilityElement(children: .ignore)
            .accessibilityLabel(values.spoken)
        }
    }
}

/// What this Mac's bolus, or one from anywhere else, is doing, with its Cancel.
struct BolusUnderWay: View {
    let client: RemoteClient

    var body: some View {
        VStack(spacing: 8) {
            if let line = BolusWords.line(client) {
                Text(line.text).font(.callout.weight(.medium)).foregroundStyle(line.tone.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            // Above the button, which then never moves from under the pointer.
            if !BolusWords.isCancelling(client), let note = BolusWords.cancelNote(client) {
                Text(note).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Never gated, and never asked about.
            if client.canCancel {
                CancelButton(client: client)
            }
        }
    }
}

struct CancelButton: View {
    let client: RemoteClient

    var body: some View {
        CancelAction(client: client).fontWeight(.semibold).buttonStyle(FilledButton(color: BolusColor.cancel))
    }
}

/// Cancel, in either panel: never gated and never asked about. While one is on its way it says so, and is there again
/// when the pump hasn't stopped.
struct CancelAction: View {
    let client: RemoteClient

    var body: some View {
        let isCancelling = BolusWords.isCancelling(client)
        Button(isCancelling ? "Cancelling…" : "Cancel bolus", role: .destructive) {
            let event = NSApp.currentEvent
            client.cancelBolus(clicks: event?.type == .leftMouseUp ? event?.clickCount ?? 1 : 1)
        }
        .disabled(isCancelling)
    }
}

extension BolusWords.Tone {
    var color: Color {
        switch self {
        case .going: return AppTheme.insulin
        case .done: return AppTheme.inRange
        case .warning: return .orange
        case .bad: return .red
        }
    }
}

/// Where an entry stands: what is typed against what counts, and what has to be answered before it goes on.
@MainActor
struct EntryState {
    let client: RemoteClient
    let draft: DoseDraft
    let typed: String
    var facts: ClientFacts { client.facts }

    /// What has to be answered first, once what is typed is what counts.
    var question: DoseDraft.Question? {
        draft.agrees(typed, facts) && client.startBlock == nil ? draft.question(facts) : nil
    }

    var isReady: Bool { draft.agrees(typed, facts) && draft.isReady(facts) && client.startBlock == nil }
}

/// The amount, typed. The dose follows the typing; the field shows what counts once it's left, or on Return.
struct AmountField: View {
    let client: RemoteClient
    let draft: DoseDraft
    @Binding var typed: String
    var size: CGFloat = 52
    /// As wide as what is typed, for a unit beside it.
    var isTight = false
    @FocusState private var typing: Bool

    private var facts: ClientFacts { client.facts }

    var body: some View {
        let font = Font.system(size: size, weight: .semibold, design: .rounded)
        if isTight {
            Text(typed.isEmpty ? "0" : typed).font(font).lineLimit(1).padding(.horizontal, 5).hidden()
                .accessibilityHidden(true).overlay { field.font(font) }
        } else {
            field.font(font)
        }
    }

    private var field: some View {
        TextField("0", text: $typed)
            .multilineTextAlignment(.center)
            .textFieldStyle(.plain).frame(maxWidth: .infinity).focused($typing)
            .accessibilityLabel(draft.isInGrams(facts) ? "Carbs in grams" : "Units")
            .onChange(of: typed) { _, text in client.edit { draft, facts in draft.take(text, facts) } }
            .onSubmit { show() }
            .onChange(of: typing) { _, now in if !now { show() } }
            .onChange(of: draft.isInGrams(facts)) { show() }
            .onChange(of: draft.mode) { show() }
            .onAppear {
                show()
                typing = true
            }
    }

    private func show() { typed = client.draft?.typedText(facts) ?? "" }
}

/// The amount in carbs or units, by the phone's steps, and the dose it comes to.
private struct EntryView: View {
    let client: RemoteClient
    let draft: DoseDraft
    @State private var typed = ""

    private var facts: ClientFacts { client.facts }
    private var inGrams: Bool { draft.isInGrams(facts) }
    private var state: EntryState { EntryState(client: client, draft: draft, typed: typed) }

    var body: some View {
        let question = state.question
        Picker("", selection: Binding(get: { draft.mode }, set: { mode in client.edit { d, _ in d.setMode(mode) } })) {
            Text(facts.carbsOff ? "Food" : "Carbs").tag(DoseDraft.Mode.carbs)
            Text("Units").tag(DoseDraft.Mode.units)
        }
        .pickerStyle(.segmented).labelsHidden()

        VStack(spacing: 2) {
            HStack(spacing: 12) {
                step(up: false)
                AmountField(client: client, draft: draft, typed: $typed)
                step(up: true)
            }
            Text(inGrams ? "grams of carbs" : draft.mode == .carbs ? "units for food" : "units").font(.callout)
                .foregroundStyle(.secondary)
        }

        // Centered in what is left, so the dose sits between the amount and the button.
        VStack(spacing: 6) {
            if let note = draft.typedNote(typed, facts) {
                Text(note).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
            } else if let question {
                if let reading = facts.glucose?.value.mgdl {
                    Text("\(reading) mg/dL").font(.title2.weight(.semibold))
                        .foregroundStyle(AppTheme.glucoseColor(reading, stale: facts.glucoseIsStale))
                }
                if let why = BolusWords.why(question, facts) {
                    Text(why).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Text(BolusWords.title(question)).font(.headline)
            } else {
                summary
            }
        }
        .frame(maxHeight: .infinity)
        if let question {
            // Its answers are the way on: each is the dose it leads to.
            QuestionView(client: client, question: question, carbsOff: facts.carbsOff)
        } else {
            // To the confirmation: nothing is sent before Confirm there, so Return may press it.
            Button {
                client.arm()
            } label: {
                Text(action).font(.title3.weight(.semibold)).frame(height: 44)
            }
            .buttonStyle(FilledButton(color: BolusColor.dose)).keyboardShortcut(.defaultAction)
            .disabled(!state.isReady).held(for: 0)
        }
    }

    /// The dose it goes on with, or what is still missing.
    private var action: String {
        if state.isReady, let dose = draft.dose(facts) { return "Bolus \(formatUnits(Double(dose) / 1000))" }
        if client.startBlock != nil { return "Can't bolus now" }
        return draft.typedText(facts).isEmpty ? "Enter an amount" : "Bolus"
    }

    private func step(up: Bool) -> some View {
        Button {
            client.edit { draft, facts in draft.step(up: up, facts) }
            typed = client.draft?.typedText(facts) ?? ""
        } label: {
            Image(systemName: up ? "plus" : "minus").frame(width: 28, height: 28)
        }
        .buttonRepeatBehavior(.enabled).accessibilityLabel(up ? "More" : "Less")
    }

    @ViewBuilder private var summary: some View {
        if let block = client.startBlock {
            Text(block.text(noPumpScreen: BolusWords.noPumpScreen(client))).foregroundStyle(.orange)
                .multilineTextAlignment(.center)
        } else if let problem = draft.problem(facts) {
            Text(BolusWords.problem(problem)).foregroundStyle(.orange).multilineTextAlignment(.center)
        } else if !draft.typedText(facts).isEmpty || (draft.dose(facts) ?? 0) > 0 {
            if draft.mode == .carbs, let dose = draft.dose(facts) {
                Text(formatUnits(Double(dose) / 1000)).font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(BolusColor.dose)
                if dose > 0, draft.typedText(facts).isEmpty {
                    Text("Correction only").font(.callout).foregroundStyle(.secondary)
                }
            }
            if draft.isOverLimit(facts) {
                Text("Over the limit of \(formatUnits(Double(facts.dialMaxMilliunits) / 1000))").foregroundStyle(
                    .orange)
            }
            if let message = draft.message(facts) {
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        } else {
            Text("Type the amount, or use − and +").font(.callout).foregroundStyle(.tertiary)
        }
    }
}

/// The answers to what has to be asked, side by side as on the watch: each is the dose it leads to, the one that takes
/// the reading in blue.
private struct QuestionView: View {
    let client: RemoteClient
    let question: DoseDraft.Question
    let carbsOff: Bool

    var body: some View {
        HStack(spacing: 10) {
            switch question {
            case .staleReading(let include, let without):
                choice("Include it", include, yes: true)
                choice(carbsOff ? "No correction" : "Carbs only", without, yes: false)
            case .correction(let above, let with, let without):
                choice(above ? "Add correction" : "Reduce", with, yes: true)
                choice(above ? (carbsOff ? "No correction" : "Carbs only") : "Don't reduce", without, yes: false)
            }
        }
    }

    private func choice(_ title: String, _ milliunits: Int?, yes: Bool) -> some View {
        let over = (milliunits ?? 0) > client.facts.dialMaxMilliunits
        return Button {
            client.edit { draft, facts in _ = draft.answer(question, yes: yes, facts) }
            // On to the confirmation, unless there is more to ask.
            client.arm()
        } label: {
            VStack(spacing: 3) {
                Text(title).font(.callout)
                Text(over ? "Over limit" : milliunits.map { formatUnits(Double($0) / 1000) } ?? "--")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
            }
            .frame(height: 64)
        }
        .buttonStyle(FilledButton(color: yes ? BolusColor.take : BolusColor.leave)).disabled(over)
    }
}

/// The dose as it will be sent, and the one button that sends it. It can't be changed here: Back starts again from the
/// entry.
private struct ConfirmView: View {
    let client: RemoteClient
    let dose: ArmedDose

    var body: some View {
        // It fits as it is; larger text scrolls rather than lose a line of what is being confirmed.
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 4) {
                        Text(formatUnits(Double(dose.milliunits) / 1000))
                            .font(.system(size: 52, weight: .bold, design: .rounded))
                            .foregroundStyle(BolusColor.dose)
                        Text(BolusWords.parts(dose).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    if !dose.confirmed.isEmpty {
                        Text("You chose to go on: \(dose.confirmed.map(BolusWords.asked).joined(separator: ", "))")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    ExtendView(client: client, dose: dose)
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        if let block = client.armBlock {
            Text(BolusWords.block(block, noPumpScreen: BolusWords.noPumpScreen(client)))
                .foregroundStyle(.orange).multilineTextAlignment(.center)
        }
        ConfirmButton(client: client, dose: dose, height: 44).buttonStyle(FilledButton(color: BolusColor.go))
    }
}

/// The one step that sends insulin, in either panel: not at once, not while something holds it, and by a click alone,
/// never from the keyboard.
struct ConfirmButton: View {
    let client: RemoteClient
    let dose: ArmedDose
    var height: CGFloat?

    private struct Shown: Hashable {
        let dose: ArmedDose
        let isBlocked: Bool
    }

    var body: some View {
        Button {
            client.deliver()
        } label: {
            Text("Confirm bolus").font(height == nil ? nil : .title3.weight(.semibold)).frame(height: height)
        }
        .disabled(client.armBlock != nil)
        .held(for: Shown(dose: dose, isBlocked: client.armBlock != nil))
        .focusable(false)
    }
}

/// Takes no click for a moment once it shows, or once what it would do changes. The steps to a bolus, and Cancel before
/// them, have their buttons in one place: a double-click, or a hurried run of clicks on Cancel, must not go through them.
private struct Held<ID: Hashable>: ViewModifier {
    let id: ID
    @State private var ready: ID?

    func body(content: Content) -> some View {
        content.disabled(ready != id)
            .task(id: id) {
                try? await Task.sleep(for: .milliseconds(900))
                if !Task.isCancelled { ready = id }
            }
    }
}

extension View {
    func held<ID: Hashable>(for id: ID) -> some View { modifier(Held(id: id)) }
}

/// The watch app's colors for the same things.
enum BolusColor {
    /// Taking the correction, the reduction or the old reading.
    static let take = Color(red: 0.18, green: 0.29, blue: 0.48)
    /// Leaving it.
    static let leave = Color(white: 0.36)
    /// On to the confirmation, and the dose itself.
    static let dose = AppTheme.insulin
    /// Sending, and going on from what the phone asked.
    static let go = Color(red: 0.13, green: 0.55, blue: 0.24)
    static let cancel = Color(red: 0.80, green: 0.16, blue: 0.16)
    static let clear = Color(red: 0.69, green: 0.35, blue: 0)
}

/// A button filled with its color whether or not the panel has the keyboard; the system's turn gray without it.
struct FilledButton: ButtonStyle {
    let color: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity).padding(.horizontal, 10).frame(minHeight: 36)
            .foregroundStyle(isEnabled ? .white : .secondary)
            .background(isEnabled ? AnyShapeStyle(color) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.75 : 1).contentShape(.rect)
    }
}

/// Part now and the rest over a time, when the pump takes one from here (a Mobi).
struct ExtendView: View {
    let client: RemoteClient
    let dose: ArmedDose
    /// Its choices in one row.
    var isRow = false

    var body: some View {
        let choices = dose.extendChoices(client.facts)
        if !choices.isEmpty {
            let layout = isRow ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 14))
            layout {
                Toggle(
                    "Extend",
                    isOn: Binding(
                        get: { dose.extended != nil },
                        set: { on in client.extend(on ? Self.first(choices) : nil) }))
                if let part = dose.extended {
                    HStack {
                        Picker("Now", selection: percent(part, choices)) {
                            ForEach(choices.keys.sorted(), id: \.self) { Text("\($0)% now").tag($0) }
                        }
                        Picker("Over", selection: duration(part)) {
                            ForEach(choices[part.nowPercent] ?? [], id: \.self) { Text(formatDuration($0)).tag($0) }
                        }
                    }
                    .labelsHidden()
                    if !isRow { Text(Self.words(part)).font(.callout.weight(.medium)) }
                }
            }
        }
    }

    static func words(_ part: ExtendedRequest) -> String {
        "\(formatUnits(Double(part.nowMilliunits) / 1000)) now, \(formatUnits(Double(part.laterMilliunits) / 1000)) over \(formatDuration(Double(part.durationSeconds)))"
    }

    /// Half now over two hours where that fits, else the nearest that does.
    static func first(_ choices: [Int: [TimeInterval]]) -> ExtendedBolus.Choice? {
        guard let percent = choices.keys.min(by: { (abs($0 - 50), $0) < (abs($1 - 50), $1) }),
            let duration = choices[percent]?.min(by: { abs($0 - 7200) < abs($1 - 7200) })
        else { return nil }
        return ExtendedBolus.Choice(nowPercent: percent, duration: duration)
    }

    private func percent(_ part: ExtendedRequest, _ choices: [Int: [TimeInterval]]) -> Binding<Int> {
        Binding(
            get: { part.nowPercent },
            set: { percent in
                // The same duration when the new share still takes it, else the longest it does.
                let fit = choices[percent] ?? []
                let kept = TimeInterval(part.durationSeconds)
                guard let duration = fit.contains(kept) ? kept : fit.last else { return }
                client.extend(.init(nowPercent: percent, duration: duration))
            })
    }

    private func duration(_ part: ExtendedRequest) -> Binding<TimeInterval> {
        Binding(
            get: { TimeInterval(part.durationSeconds) },
            set: { client.extend(.init(nowPercent: part.nowPercent, duration: $0)) })
    }
}

/// An outcome nobody knows, on a pump with no screen: what was sent beside what the pump shows, and clearing it.
struct ReviewView: View {
    let client: RemoteClient
    let review: OutcomeReview

    var body: some View {
        VStack(spacing: 12) {
            switch review.stage {
            case .reading:
                ProgressView("Reading the pump")
            case .shown(let shown), .clearing(let shown):
                Text(
                    shown.outcomes.count > 1
                        ? "\(shown.outcomes.count) boluses: outcome unknown" : "Last bolus: outcome unknown"
                )
                .font(.headline)
                ScrollView {
                    VStack(spacing: 8) {
                        // By position: two boluses of one size and age read the same.
                        ForEach(Array(BolusWords.review(shown, client.facts).enumerated()), id: \.offset) { _, line in
                            Text(line).font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                if case .clearing = review.stage {
                    ProgressView("Clearing")
                } else if review.canClear(client.facts) {
                    Text("Clear it only if you know what was delivered.").font(.callout).foregroundStyle(.orange)
                    Button("Clear, allow a bolus") { client.clearReviewed() }
                        .buttonStyle(FilledButton(color: BolusColor.clear))
                } else {
                    Text("This reading is too old to clear from.").foregroundStyle(.secondary)
                    readAgain
                }
            case .none(let problem): Text(BolusWords.problem(problem)).multilineTextAlignment(.center)
            case .answered(let result): Text(BolusWords.cleared(result)).multilineTextAlignment(.center)
            case .noAnswer:
                // A clear may have gone through with only its answer lost.
                Text("No answer from the iPhone").multilineTextAlignment(.center)
                readAgain
            }
            Spacer(minLength: 0)
            if client.canCancel { BolusUnderWay(client: client) }
            Button("Back") { client.endReview() }.controlSize(.large)
        }
        .padding(16)
    }

    /// While there is still something to review.
    @ViewBuilder private var readAgain: some View {
        if client.reviewOffered { Button("Read again") { client.beginReview() } }
    }
}
