import PhoneApp
import PumpSession
import SwiftUI
import faBolusCore

/// Pairing: the phone looks for pumps in pairing mode, the user picks theirs and types the code it shows.
struct PairingSheet: View {
    @Bindable var model: AppModel
    let onDone: () -> Void
    /// The warning about replacing a paired pump that can't be reached, a bolus on it unsettled, is up.
    @State private var confirmLeaving = false
    /// The charging-pad warning about replacing the paired pump is up, and whether the user had already chosen to
    /// leave a bolus on it unsettled.
    @State private var confirmReplacing = false
    @State private var replacingLeavesBolus = false
    /// The paired pump is being let go for the one picked: its link comes back so it can be told to unpair, and
    /// that link coming up, or failing, isn't the new pump pairing. The sheet can't be left meanwhile, so leaving
    /// can't race the let-go. Once the paired pump is let go, leaving abandons the new pump's pairing and no pump
    /// is paired, as when the new pump fails to pair.
    @State private var lettingGo = false
    @State private var code = ""
    @State private var selected: AppModel.FoundPump?
    @State private var pairing = false
    @State private var error: String?
    /// Keep the code of a pump whose code doesn't change, to fill in next time.
    @State private var saveCode = false
    @State private var showRecall = false
    @Environment(\.openURL) private var openURL

    /// The words for the pump picked, or the generic ones before one is.
    private var wording: PumpWording { PumpWording(selected?.model.capabilities ?? .unknown) }

    /// The words of a pump that walks the user through pairing (no screen of its own): the one picked, or
    /// before one is, the first model this build connects to that pairs that way. `nil` keeps the sheet as a
    /// pump with its own screen has it.
    private var stepsModel: PumpModel? {
        if let selected { return PumpWording(selected.model.capabilities).pairingSteps == nil ? nil : selected.model }
        return PumpModel.allCases.first {
            model.pump.support.connects.contains($0) && PumpWording($0.capabilities).pairingSteps != nil
        }
    }

    private var stepsWording: PumpWording? { stepsModel.map { PumpWording($0.capabilities) } }

    /// The step the pumps heard put the user in, from the step they advertise (`nil` while none says).
    private var phase: MobiPairingPhase? {
        MobiPairingPhase.current(steps: model.pumpsFound.map(\.pairingStep))
    }

    private var savesCode: Bool { selected?.model.capabilities.hasReusablePairingCode == true }

    var body: some View {
        NavigationStack {
            Form {
                if let steps = stepsWording?.pairingSteps {
                    Section("Pairing a \(stepsModel?.displayName ?? "pump")") {
                        ForEach(Array(MobiPairingPhase.allCases.enumerated()), id: \.offset) { index, step in
                            stepRow(index + 1, steps[step] ?? "", step: step)
                        }
                    }
                }
                Section {
                    if model.linkFailure == .pumpNotFound {
                        // The scan stops after a while; the paired pump, if any, has reconnected meanwhile.
                        Button("Search again") {
                            error = nil
                            Task { await model.scanForPumps() }
                        }
                    } else if model.pumpsFound.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Looking for pumps in pairing mode…").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.pumpsFound) { pump in
                        Button {
                            selected = pump
                        } label: {
                            HStack {
                                Text(pump.name ?? "Unnamed pump")
                                Spacer()
                                if selected == pump { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .disabled(!pump.model.capabilities.canConnect)
                    }
                } header: {
                    Text("Pump")
                } footer: {
                    if let note = model.pumpsFound.lazy.filter({ !$0.model.capabilities.canConnect })
                        .compactMap({ PumpWording.notConnectedYet($0.model) }).first
                    {
                        Text(note)
                    } else if model.linkFailure == .pumpNotFound || model.pumpsFound.isEmpty,
                        let help = stepsWording?.pumpNotFoundHelp
                    {
                        Text(help)
                    }
                }
                Section {
                    TextField(wording.codePrompt, text: $code)
                        .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.title2.monospaced())
                    if savesCode { Toggle(wording.saveCodeLabel, isOn: $saveCode) }
                } header: {
                    Text("Pairing code")
                } footer: {
                    Text(wording.pairingInstructions)
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section {
                    Button {
                        pair()
                    } label: {
                        HStack {
                            Spacer()
                            if pairing { ProgressView() } else { Text("Pair") }
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil || !PumpPairingCode.isValid(code) || pairing)
                }
            }
            .navigationTitle("Connect to pump")
            .confirmationDialog(
                PumpWording.unreachableBolusTitle, isPresented: $confirmLeaving, titleVisibility: .visible
            ) {
                Button(PumpWording.pairAnotherAnyway, role: .destructive) { pair(leavingUnsettledBolus: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(PumpWording.unreachableBolusBody)
            }
            .confirmationDialog(
                UnpairAdvisory.replaceTitle, isPresented: $confirmReplacing, titleVisibility: .visible
            ) {
                Button(UnpairAdvisory.replaceConfirm, role: .destructive) {
                    pair(leavingUnsettledBolus: replacingLeavesBolus, chargingPadWarned: true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    [UnpairAdvisory.replaceBody, selected.flatMap { model.replacingPumpWarning(for: $0) }]
                        .compactMap { $0 }.joined(separator: " "))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone).disabled(lettingGo) }
            }
            .interactiveDismissDisabled(lettingGo)
            .task { await model.scanForPumps() }
            // Leaving without pairing (Cancel, a swipe) brings the paired pump back, unless it was let go for the
            // new one.
            .onDisappear { Task { await model.endPairingScan() } }
            .onChange(of: model.pumpsFound) { _, found in
                if selected == nil, found.count == 1, found[0].model.capabilities.canConnect { selected = found[0] }
            }
            .onChange(of: selected) { _, pump in
                // A pump whose code doesn't change gets the saved one, if the user kept it.
                guard pump?.model.capabilities.hasReusablePairingCode == true, let saved = model.savedPairingCode else {
                    return
                }
                saveCode = true
                if code.isEmpty { code = saved }
            }
            .onChange(of: model.linkFailure) { _, failure in
                if let failure, !lettingGo {
                    error = PumpMessages.text(failure, wording: wording)
                    pairing = false
                }
            }
            .onChange(of: model.pump.link) { _, link in
                guard link == .connected, pairing, !lettingGo else { return }
                if savesCode { model.savePairingCode(saveCode ? code.trimmingCharacters(in: .whitespaces) : nil) }
                // A pump on the FDA's recall list is warned about before the sheet closes; the user goes on.
                if model.recallWarning != nil { showRecall = true } else { onDone() }
            }
            .alert(model.recallWarning?.title ?? "", isPresented: $showRecall) {
                Button("Read the FDA's notice") {
                    if let url = model.recallWarning?.url { openURL(url) }
                    model.acknowledgeRecall()
                    onDone()
                }
                Button("Continue with this pump", role: .cancel) {
                    model.acknowledgeRecall()
                    onDone()
                }
            } message: {
                Text(model.recallWarning?.message ?? "")
            }
        }
    }

    /// One pairing step: done before the current one, emphasised at it, plain after; all plain while no
    /// pump has said which step it is at.
    private func stepRow(_ number: Int, _ text: String, step: MobiPairingPhase) -> some View {
        let order = MobiPairingPhase.allCases
        let current = phase.flatMap { order.firstIndex(of: $0) }
        let index = order.firstIndex(of: step) ?? 0
        let done = current.map { index < $0 } ?? false
        let now = current == index
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle\(now ? ".fill" : "")")
                .foregroundStyle(done ? AnyShapeStyle(.green) : now ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(text).fontWeight(now ? .semibold : .regular).foregroundStyle(done ? .secondary : .primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : now ? "Current step" : "")
    }

    /// Pairs the pump picked. Another pump than the paired one is held while a bolus only faBolus can stop or
    /// settle is on the paired one: refused while it can be reached, and after a warning when it can't. Another
    /// pump in place of a paired one that pairs again only on its charging pad (a Mobi) is paired only after the
    /// charging-pad warning; the paired one is then told to unpair, where it can be reached, and forgotten before
    /// the new one pairs (`AppModel.pair`).
    private func pair(leavingUnsettledBolus: Bool = false, chargingPadWarned: Bool = false) {
        guard let selected else { return }
        error = nil
        pairing = true
        // From the tap, not from the first await, so the sheet can't be left between the checks and the let-go.
        lettingGo = model.pairingLetsGoOfPairedPump(for: selected)
        Task {
            defer { lettingGo = false }
            if !leavingUnsettledBolus {
                switch await model.pairingBlock(for: selected) {
                case .bolusOnReachablePump?:
                    error = PumpWording.pairOtherRefusal
                    pairing = false
                    return
                case .bolusOnUnreachablePump?:
                    confirmLeaving = true
                    pairing = false
                    return
                case nil: break
                }
            }
            if !chargingPadWarned, model.replacingPumpWarning(for: selected) != nil {
                replacingLeavesBolus = leavingUnsettledBolus
                confirmReplacing = true
                pairing = false
                return
            }
            do {
                if let refusal = try await model.pair(
                    selected, code: code.trimmingCharacters(in: .whitespaces),
                    leavingUnsettledBolus: leavingUnsettledBolus, chargingPadWarned: chargingPadWarned)
                {
                    // The paired pump wasn't let go (a bolus found on it once it came back, an unpair under way):
                    // nothing was paired.
                    error = refusal
                    pairing = false
                }
            } catch let refusal as PumpSession.PairingRefusal {
                self.error = Self.text(refusal, model: selected.model, wording: wording)
                pairing = false
            } catch {
                pairing = false
            }
        }
    }

    static func text(_ refusal: PumpSession.PairingRefusal, model: PumpModel, wording: PumpWording) -> String {
        switch refusal {
        case .invalidCode: return wording.invalidCode
        case .mobiNotSupported: return PumpWording.notConnectedYet(model) ?? PumpWording.connectsOnly()
        case .unknownModel: return PumpWording.connectsOnly()
        case .bolusOnPairedPump: return PumpWording.pairOtherRefusal
        case .unpairUnderWay: return PumpWording.unpairUnderWay
        case .watchHoldsPump: return "The watch has the pump. Under Settings, Pump, choose Use this iPhone instead."
        }
    }
}

/// Shown once at first launch while no pump is paired. Skippable; the dashboard keeps offering pairing.
struct ConnectPumpOnboardingView: View {
    @Bindable var model: AppModel
    @State private var showPairing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 56)).foregroundStyle(
                        .tint
                    )
                    .accessibilityHidden(true)
                    Text("Connect your pump").font(.title.bold())
                    Text(
                        "faBolus needs a pump connection to show your glucose and let you give a bolus. Connect now, or skip and connect later from the dashboard."
                    )
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Text(RegulatoryCopy.firstRun).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(
                        .center)
                    Button {
                        showPairing = true
                    } label: {
                        Text("Connect a pump").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Skip for now") { model.settings.hasCompletedOnboarding = true }.foregroundStyle(.secondary)
                    Divider().padding(.vertical, 4)
                    VStack(spacing: 8) {
                        Text("Optional: a backup glucose feed").font(.headline)
                        Text(
                            "faBolus can read Dexcom Share, or a G6 or G7 directly alongside the Dexcom app, as a backup. It's used only while the pump's own reading is stale."
                        )
                        .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        NavigationLink("Set up backup CGM") { CgmSettingsView(model: model) }.buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .interactiveDismissDisabled()
        }
        .sheet(isPresented: $showPairing) {
            PairingSheet(model: model) {
                showPairing = false
                if model.pairing != nil { model.settings.hasCompletedOnboarding = true }
            }
        }
    }
}
