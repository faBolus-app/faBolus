import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI
import WatchContent
import faBolusCore
import faBolusDesign

/// The bolus being entered, one step at a time. No button here answers to the double tap of finger and thumb, which can
/// happen by itself.
struct BolusFlowView: View {
    let flow: WatchFlow

    var body: some View {
        CoverFrame(title: title, close: { flow.back() }, symbol: symbol, closeLabel: closeLabel) {
            switch flow.step {
            case .intro: IntroView(flow: flow)
            case .entry: EntryView(flow: flow)
            case .question: FitOrScroll { _ in QuestionView(flow: flow) }
            case .confirm:
                FitOrScroll {
                    ConfirmView(flow: flow, room: $0)
                } footer: {
                    // In sight whatever is above it: what sends the dose is never off the screen.
                    ConfirmControl(flow: flow)
                }
            case .extend: FitOrScroll { _ in ExtendView(flow: flow) }
            case nil: EmptyView()
            }
        }
    }

    private var isFirst: Bool { flow.step == .intro || flow.step == .entry }
    private var symbol: String { isFirst ? "xmark" : "chevron.left" }
    private var closeLabel: String { isFirst ? "Close without a bolus" : "Back" }
    private var title: String {
        switch flow.step {
        case .extend: return "Extend"
        case .confirm: return "Confirm"
        default: return "Bolus"
        }
    }
}

struct IntroView: View {
    let flow: WatchFlow

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text(
                    "Bolusing from the watch is off until you turn it on. Turn it on or off in faBolus on your iPhone."
                )
                .font(.footnote).multilineTextAlignment(.center)
                Button("Continue") { flow.continueFromIntro() }
            }
        }
    }
}

/// Carbs through the calculator, or units: with − and +, or the Crown.
struct EntryView: View {
    let flow: WatchFlow
    @State private var crown = 0.0
    @State private var counted = 0
    @FocusState private var hasCrown: Bool

    private var client: RemoteClient { flow.client }

    var body: some View {
        if let draft = client.draft {
            let facts = client.facts
            FitOrScroll {
                entry(draft, facts, $0)
            } footer: {
                // Clear of the screen's round corners.
                WideButton("Deliver", isOn: flow.canGoOn, minHeight: 34) { flow.goOn() }.padding(.horizontal, 10)
            }
            .padding(.horizontal, 2)
            .focusable()
            .focused($hasCrown)
            .digitalCrownRotation(
                $crown, from: -100_000, through: 100_000, by: 1, sensitivity: .low, isContinuous: false,
                isHapticFeedbackEnabled: true
            )
            .onChange(of: crown) { _, turned in
                // A step for each notch, as many as a quick turn passed.
                let notch = Int(turned.rounded())
                for _ in 0..<min(20, abs(notch - counted)) { flow.stepAmount(up: notch > counted) }
                counted = notch
            }
            .onAppear { hasCrown = true }
            .onChange(of: flow.card == nil) { _, isOnTop in hasCrown = isOnTop }
        }
    }

    private func entry(_ draft: DoseDraft, _ facts: ClientFacts, _ room: Room) -> some View {
        let isRoomy = room == .roomy
        return VStack(spacing: isRoomy ? 4 : 2) {
            if isRoomy {
                modeButton(draft, facts)
                suspended(facts)
            } else {
                // Beside each other where they fit, which leaves the dose in sight.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        modeButton(draft, facts)
                        suspended(facts, short: true)
                    }
                    VStack(spacing: 2) {
                        modeButton(draft, facts)
                        suspended(facts, short: true)
                    }
                }
            }
            HStack(spacing: 4) {
                StepButton(isUp: false, size: isRoomy ? 44 : 38) { flow.stepAmount(up: false) }
                Text(amount(draft, facts))
                    .font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit().neverCut()
                    .foregroundStyle(BolusWords.Tone.going.color)
                    .frame(maxWidth: .infinity)
                StepButton(isUp: true, size: isRoomy ? 44 : 38) { flow.stepAmount(up: true) }
            }
            if draft.mode == .carbs {
                Text(WatchWords.preview(draft, facts)).font(.caption).foregroundStyle(.secondary).neverCut()
                if let message = WatchWords.message(draft, facts) {
                    Text(message).font(room == .compact ? .system(size: 11) : .caption2).foregroundStyle(.yellow)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private func modeButton(_ draft: DoseDraft, _ facts: ClientFacts) -> some View {
        Button {
            flow.toggleMode()
        } label: {
            Label(mode(draft, facts), systemImage: "arrow.left.arrow.right").lineLimit(1)
                .font(.caption).padding(.horizontal, 10).padding(.vertical, 3)
                .background(Color(white: 0.2), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Entering \(mode(draft, facts)). Tap to change")
    }

    @ViewBuilder private func suspended(_ facts: ClientFacts, short: Bool = false) -> some View {
        if let text = WatchWords.suspended(facts, short: short) {
            Text(text).font(.caption2).lineLimit(1).foregroundStyle(.red)
        }
    }

    private func mode(_ draft: DoseDraft, _ facts: ClientFacts) -> String {
        draft.mode == .units ? "Units" : facts.carbsOff ? "Food" : "Carbs"
    }

    private func amount(_ draft: DoseDraft, _ facts: ClientFacts) -> String {
        if draft.mode == .units { return WatchWords.units(draft.unitsMilliunits) }
        return facts.carbsOff ? WatchWords.units(draft.foodMilliunits) : "\(draft.carbsGrams) g"
    }
}

struct StepButton: View {
    let isUp: Bool
    var size: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isUp ? "plus" : "minus").font(.title3.bold())
                .frame(width: size, height: size).background(Color(white: 0.2), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isUp ? "More" : "Less")
    }
}

/// Grey while a tap can't do anything, so it never looks ready when it isn't.
struct WideButton: View {
    let title: String
    let isOn: Bool
    let fill: Color
    let minHeight: CGFloat
    let action: () -> Void

    init(
        _ title: String, isOn: Bool = true, fill: Color = AppTheme.insulin, minHeight: CGFloat = 36,
        action: @escaping () -> Void
    ) {
        self.minHeight = minHeight
        self.title = title
        self.isOn = isOn
        self.fill = fill
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).neverCut()
                .frame(maxWidth: .infinity, minHeight: minHeight).padding(.horizontal, 6)
                .foregroundStyle(isOn ? .white : .secondary)
                .background(isOn ? fill : Color(white: 0.2), in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
    }
}

/// Correct or not, or use an old reading or not: two halves, each with the whole dose it gives. When the doses move under
/// the user, that is said first and a tap chooses nothing.
struct QuestionView: View {
    let flow: WatchFlow

    private var facts: ClientFacts { flow.client.facts }

    var body: some View {
        if let change = flow.questionChange {
            Button {
                flow.sawQuestionChange()
            } label: {
                VStack(spacing: 8) {
                    reading
                    Text(change == .gone ? "Nothing to choose now" : "Choose again").font(.headline)
                    Text(change == .gone ? "Tap to see the dose" : "Tap to see the doses")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else if let asked = flow.asked {
            VStack(spacing: 4) {
                reading
                if let why = BolusWords.why(asked, facts) {
                    Text(why).font(.caption2).foregroundStyle(isOldReading ? .yellow : .secondary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                Text(BolusWords.title(asked)).font(.caption).lineLimit(1).minimumScaleFactor(0.6)
                HStack(spacing: 6) {
                    ForEach(WatchWords.answers(asked, facts)) { answer in
                        Button {
                            flow.answer(yes: answer.yes)
                        } label: {
                            VStack(spacing: 4) {
                                Text(answer.label).font(.caption2).lineLimit(2).minimumScaleFactor(0.6)
                                Text(answer.dose).font(.headline).neverCut()
                            }
                            .multilineTextAlignment(.center)
                            .foregroundStyle(answer.isOffered ? .white : .secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(
                                answer.yes ? Color(red: 0.18, green: 0.29, blue: 0.48) : Color(white: 0.2),
                                in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(!answer.isOffered)
                    }
                }
            }
        }
    }

    private var isOldReading: Bool { facts.glucoseIsStale }

    /// In its range's color only while it is current.
    @ViewBuilder private var reading: some View {
        let face = GlucoseFace(facts.snapshot(), at: facts.now.date)
        Text("BG ").font(.headline) + Text("\(face.text) mg/dL").font(.headline).foregroundStyle(face.color)
    }
}

/// The dose and what it is made of.
struct ConfirmView: View {
    let flow: WatchFlow
    let room: Room

    var body: some View {
        if let armed = flow.client.armed {
            if let block = flow.client.armBlock {
                VStack(spacing: 6) {
                    Text(WatchWords.block(block)).font(.headline)
                    Text("Nothing was sent. Go back and start over.").font(.caption2).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
            } else {
                // Small in the end rather than scrolled: what the user goes on over has to be read before the turn.
                VStack(spacing: room == .roomy ? 4 : 0) {
                    HStack(spacing: 10) {
                        Text(WatchWords.units(armed.milliunits))
                            .font(
                                room == .roomy
                                    ? .system(.title2, design: .rounded, weight: .semibold)
                                    : .system(size: 23, weight: .semibold, design: .rounded)
                            )
                            .foregroundStyle(BolusWords.Tone.going.color).neverCut()
                        if armed.extended != nil {
                            smallButton("All now") { flow.extend(nil) }
                        } else if !flow.extendChoices.isEmpty {
                            smallButton("Extend") { flow.openExtend() }
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                    Group {
                        if let split = WatchWords.split(armed, flow.client.facts) {
                            Text(split.withUnitsKept)
                                .foregroundStyle(armed.extended == nil ? Color.secondary : .yellow)
                        }
                        if !armed.confirmed.isEmpty {
                            Text(BolusWords.wentOn(armed.confirmed)).foregroundStyle(.yellow)
                        }
                    }
                    .font(room == .roomy ? .caption2 : .system(size: 11.5)).multilineTextAlignment(.center)
                }
            }
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.caption).buttonStyle(.plain)
            .padding(.horizontal, 12).padding(.vertical, 5).background(Color(white: 0.2), in: .capsule)
    }
}

/// What sends the dose: a whole turn of the Crown, which is more than a sleeve or a knock does and needs no aiming. With
/// VoiceOver or Switch Control on, which can't turn it, 1, 2, 3 instead.
struct ConfirmControl: View {
    let flow: WatchFlow
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var hasSwitchControl

    var body: some View {
        if flow.client.armed != nil, flow.client.armBlock == nil {
            if hasVoiceOver || hasSwitchControl {
                HStack(spacing: 8) { ForEach(1...3, id: \.self, content: number) }
            } else {
                HStack(spacing: 8) {
                    CrownDial(flow: flow, size: 36)
                    Text(flow.isChecking ? "Checking it’s you" : "Turn the Crown to bolus")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.6)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
                .padding(.horizontal, 12)
            }
        }
    }

    private func number(_ n: Int) -> some View {
        let isTapped = n <= flow.taps
        return Button {
            flow.tap(n)
        } label: {
            Text("\(n)").font(.title2.bold())
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(isTapped ? Color.green : Color(white: 0.2), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Confirm \(n) of 3")
        .accessibilityValue(isTapped ? "Done" : "")
    }
}

/// A ring that fills as the Crown turns, and empties when it rests short of a whole turn.
struct CrownDial: View {
    let flow: WatchFlow
    let size: CGFloat
    @State private var crown = 0.0
    @FocusState private var hasCrown: Bool

    /// What a whole turn moves the value by, at this range and sensitivity: found by Loop on its watch app, which confirms a
    /// bolus the same way.
    private static let perTurn = 4.0

    private struct Rest: Equatable {
        var crown: Double
        var isReady: Bool
    }

    var body: some View {
        let turned = flow.isChecking ? 1 : flow.turned
        ZStack {
            Circle().stroke(Color(white: 0.2), lineWidth: 6)
            Circle().trim(from: 0, to: turned)
                .stroke(
                    turned == 1 ? Color.green : BolusWords.Tone.going.color, style: .init(lineWidth: 6, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Image(systemName: turned == 1 ? "checkmark" : "digitalcrown.horizontal.arrow.clockwise.fill")
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(turned == 1 ? .green : .white)
        }
        .frame(width: size, height: size).padding(3)
        .animation(.easeOut(duration: 0.15), value: turned)
        .focusable()
        .focused($hasCrown)
        .digitalCrownRotation(
            $crown, from: -Self.perTurn, through: Self.perTurn, sensitivity: .low, isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: crown) { _, now in flow.turnCrown(now / Self.perTurn) }
        .task(id: Rest(crown: crown, isReady: flow.crownIsReady)) {
            // Each movement starts the wait again, and so does a dose that has to be confirmed from the start.
            try? await Task.sleep(for: .seconds(flow.restSeconds))
            guard !Task.isCancelled else { return }
            crown = 0
            flow.crownRested()
        }
        .onAppear { hasCrown = true }
        .onChange(of: flow.card == nil) { _, isOnTop in hasCrown = isOnTop }
        .accessibilityHidden(true)
    }
}

/// How much of the food's insulin goes now and how long the rest takes, stepped only through what the pump allows.
struct ExtendView: View {
    let flow: WatchFlow
    @State private var choice: ExtendedBolus.Choice?

    var body: some View {
        if let armed = flow.client.armed, let choice = choice ?? flow.extendStart {
            let split = armed.split(choice, flow.client.facts)
            VStack(spacing: 6) {
                row(
                    "\(choice.nowPercent)% now", split.map { "\(WatchWords.units($0.nowMilliunits)) now" }, choice, true
                )
                row(
                    formatDuration(choice.duration), split.map { "\(WatchWords.units($0.laterMilliunits)) later" },
                    choice,
                    false)
                Spacer(minLength: 0)
                WideButton("Use this split", isOn: split != nil) { flow.extend(choice) }
            }
        }
    }

    private func row(_ value: String, _ detail: String?, _ from: ExtendedBolus.Choice, _ share: Bool) -> some View {
        HStack(spacing: 4) {
            StepButton(isUp: false) { choice = flow.extendStep(from, share: share, up: false) }
            VStack(spacing: 0) {
                Text(value).font(.headline).foregroundStyle(BolusWords.Tone.going.color)
                Text(detail ?? "Doesn't fit").font(.caption2).foregroundStyle(.secondary)
            }
            .neverCut().frame(maxWidth: .infinity)
            StepButton(isUp: true) { choice = flow.extendStep(from, share: share, up: true) }
        }
    }
}
