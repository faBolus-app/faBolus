import MacContent
import RemoteClient
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// A bolus from this Mac: the amount, whatever has to be asked about it, then the fixed dose and 1, 2, 3. Everything
/// about the dose is `RemoteClient`'s, by the phone's own rules; the phone works it out again and decides.
struct BolusView: View {
    let client: RemoteClient

    var body: some View {
        VStack(spacing: 12) {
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
}

/// What this Mac's bolus, or one from anywhere else, is doing, with its Cancel.
struct BolusUnderWay: View {
    let client: RemoteClient

    var body: some View {
        VStack(spacing: 8) {
            if let line = BolusWords.line(client) {
                Text(line.text).font(.callout.weight(.medium)).foregroundStyle(color(line.tone))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            // Never gated, and never asked about.
            if client.canCancel {
                Button(role: .destructive) {
                    client.cancelBolus()
                } label: {
                    Text("Cancel bolus").frame(maxWidth: .infinity)
                }
                .controlSize(.large).tint(.red).buttonStyle(.borderedProminent)
            }
            if let note = BolusWords.cancelNote(client) {
                Text(note).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
        }
    }

    private func color(_ tone: BolusWords.Tone) -> Color {
        switch tone {
        case .going: return AppTheme.insulin
        case .done: return AppTheme.inRange
        case .warning: return .orange
        case .bad: return .red
        }
    }
}

/// The amount in carbs or units, by the phone's steps, and the dose it comes to.
private struct EntryView: View {
    let client: RemoteClient
    let draft: DoseDraft
    @State private var typed = ""
    @FocusState private var typing: Bool

    private var facts: ClientFacts { client.facts }
    private var inGrams: Bool { draft.isInGrams(facts) }

    var body: some View {
        Picker("", selection: Binding(get: { draft.mode }, set: { mode in client.edit { d, _ in d.setMode(mode) } })) {
            Text(facts.carbsOff ? "Food" : "Carbs").tag(DoseDraft.Mode.carbs)
            Text("Units").tag(DoseDraft.Mode.units)
        }
        .pickerStyle(.segmented).labelsHidden()

        HStack(spacing: 12) {
            step(up: false)
            TextField("0", text: $typed)
                .font(.system(size: 36, weight: .semibold, design: .rounded)).multilineTextAlignment(.center)
                .textFieldStyle(.plain).frame(width: 120).focused($typing)
                .accessibilityLabel(inGrams ? "Carbs in grams" : "Units")
            Text(inGrams ? "g" : "U").font(.title3).foregroundStyle(.secondary)
            step(up: true)
        }
        // The dose follows the typing. The field shows what counts once it's left, or on Return.
        .onChange(of: typed) { _, text in client.edit { draft, facts in draft.take(text, facts) } }
        .onSubmit { show() }
        .onChange(of: typing) { _, now in if !now { show() } }
        .onChange(of: inGrams) { show() }
        .onChange(of: draft.mode) { show() }
        .onAppear {
            show()
            typing = true
        }

        if let note = draft.typedNote(typed, facts) {
            Text(note).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
        } else if client.startBlock == nil, let question = draft.question(facts) {
            QuestionView(client: client, question: question, carbsOff: facts.carbsOff)
        } else {
            summary
        }
        Spacer(minLength: 0)
        HStack {
            Button("Back") { client.endBolus() }
            Spacer()
            Button("Review") { client.arm() }
                .buttonStyle(.borderedProminent)
                .disabled(!draft.agrees(typed, facts) || !draft.isReady(facts) || client.startBlock != nil)
        }
        .controlSize(.large)
    }

    private func show() { typed = client.draft?.typedText(facts) ?? "" }

    private func step(up: Bool) -> some View {
        Button {
            client.edit { draft, facts in draft.step(up: up, facts) }
            show()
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
        } else {
            if draft.mode == .carbs, let dose = draft.dose(facts) {
                Text(formatUnits(Double(dose) / 1000)).font(.title2.weight(.semibold))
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
        }
    }
}

/// What has to be asked about the reading before the dose is fixed, both doses shown.
private struct QuestionView: View {
    let client: RemoteClient
    let question: DoseDraft.Question
    let carbsOff: Bool

    var body: some View {
        VStack(spacing: 8) {
            switch question {
            case .staleReading(let include, let without):
                Text("The CGM reading is old").font(.headline)
                choice("Include it", include, yes: true)
                choice(carbsOff ? "No correction" : "Carbs only", without, yes: false)
            case .correction(let above, let with, let without):
                Text(above ? "Add a correction?" : "Reduce the bolus?").font(.headline)
                choice(above ? "Add correction" : "Reduce", with, yes: true)
                choice(above ? (carbsOff ? "No correction" : "Carbs only") : "Don't reduce", without, yes: false)
            }
        }
    }

    private func choice(_ title: String, _ milliunits: Int?, yes: Bool) -> some View {
        Button {
            client.edit { draft, facts in _ = draft.answer(question, yes: yes, facts) }
        } label: {
            HStack {
                Text(title)
                Spacer()
                Text(milliunits.map { formatUnits(Double($0) / 1000) } ?? "--").monospacedDigit()
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }
}

/// The dose as it will be sent, then 1, 2, 3 in order. It can't be changed here: Back starts again from the entry.
private struct ConfirmView: View {
    let client: RemoteClient
    let dose: ArmedDose
    @State private var steps = ConfirmSteps()

    var body: some View {
        // It fits as it is; larger text scrolls rather than lose a line of what is being confirmed.
        ScrollView {
            VStack(spacing: 10) {
                VStack(spacing: 4) {
                    Text(formatUnits(Double(dose.milliunits) / 1000))
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                    Text(BolusWords.parts(dose).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                if !dose.confirmed.isEmpty {
                    Text("You chose to go on: \(dose.confirmed.map(BolusWords.asked).joined(separator: ", "))")
                        .font(.callout).foregroundStyle(.orange)
                }
                ExtendView(client: client, dose: dose)
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        if let block = client.armBlock {
            Text(BolusWords.block(block, noPumpScreen: BolusWords.noPumpScreen(client)))
                .foregroundStyle(.orange).multilineTextAlignment(.center)
        } else {
            Text("Click 1, 2, 3 to deliver").font(.callout)
            HStack(spacing: 14) {
                ForEach(1...ConfirmSteps.count, id: \.self) { number in
                    Button {
                        if steps.tap(number) { client.deliver() }
                    } label: {
                        Text("\(number)").font(.title.weight(.semibold)).frame(width: 64, height: 48)
                    }
                    .tint(number <= steps.done ? AppTheme.insulin : nil)
                    .buttonStyle(.bordered)
                    // Clicked one by one: neither Return, Space nor a held key gets through all three.
                    .focusable(false)
                }
            }
        }
        Button("Back") { client.disarm() }.controlSize(.large)
            // Another dose, or the same one split another way, is confirmed from 1 again.
            .onChange(of: dose) { steps = ConfirmSteps() }
            .onChange(of: client.armBlock) { steps = ConfirmSteps() }
    }
}

/// Part now and the rest over a time, when the pump takes one from here (a Mobi).
struct ExtendView: View {
    let client: RemoteClient
    let dose: ArmedDose

    var body: some View {
        let choices = dose.extendChoices(client.facts)
        if !choices.isEmpty {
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
                Text(
                    "\(formatUnits(Double(part.nowMilliunits) / 1000)) now, \(formatUnits(Double(part.laterMilliunits) / 1000)) over \(formatDuration(Double(part.durationSeconds)))"
                )
                .font(.callout.weight(.medium))
            }
        }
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
                    Button("Clear the block") { client.clearReviewed() }.controlSize(.large)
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
