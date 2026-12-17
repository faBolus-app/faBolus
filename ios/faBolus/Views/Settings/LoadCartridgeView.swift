import PhoneApp
import SwiftUI
import faBolusCore

/// Stop and resume insulin, as Tandem's Mobi app's Actions card does it, for a pump with no screen of its own.
struct InsulinSection: View {
    @Bindable var model: AppModel
    @State private var confirming = false
    @State private var message: (title: String?, text: String)?
    @State private var working = false

    var body: some View {
        Section {
            let stopped = model.insulinStopped
            Button(stopped ? PumpTherapyCopy.resumeInsulin : PumpTherapyCopy.stopInsulin) { confirming = true }
                .foregroundStyle(stopped ? Color.green : Color.red)
                .disabled(working || model.pump.link != .connected)
            if model.managesCartridge {
                NavigationLink(PumpTherapyCopy.loadCartridge) { LoadCartridgeView(model: model) }
                    .disabled(model.pump.link != .connected)
            }
            if let message {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = message.title { Text(title).font(.footnote).fontWeight(.semibold) }
                    Text(message.text).font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Insulin")
        }
        .confirmationDialog(
            model.insulinStopped ? PumpTherapyCopy.resumeInsulin : PumpTherapyCopy.stopInsulin,
            isPresented: $confirming, titleVisibility: .visible
        ) {
            Button("Yes", role: model.insulinStopped ? nil : .destructive) { act() }
            Button("No", role: .cancel) {}
        } message: {
            Text(model.insulinStopped ? PumpTherapyCopy.resumeInsulinMessage : PumpTherapyCopy.stopInsulinMessage)
        }
    }

    private func act() {
        working = true
        let resume = model.insulinStopped
        Task {
            if resume {
                let result = await model.resumeInsulin()
                message = (result.title, result.message)
            } else {
                message = (nil, await model.stopInsulin())
            }
            working = false
        }
    }
}

/// The cartridge menu and its steps, as Tandem's Mobi app runs them: change the cartridge, fill the tubing, fill the cannula,
/// each only with insulin stopped, then the offer to resume.
struct LoadCartridgeView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var flow: Flow?
    @State private var stopFirst: Flow?
    @State private var offerResume = false
    @State private var message: String?

    enum Flow: String, Identifiable {
        case change, tubing, cannula
        var id: String { rawValue }
        var title: String {
            switch self {
            case .change: return PumpTherapyCopy.changeCartridge
            case .tubing: return PumpTherapyCopy.fillTubing
            case .cannula: return PumpTherapyCopy.fillCannula
            }
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach([Flow.change, .tubing, .cannula]) { which in
                    Button {
                        Task { await open(which) }
                    } label: {
                        LabeledContent(which.title, value: PumpTherapyCopy.start)
                    }
                }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
        }
        .navigationTitle(PumpTherapyCopy.loadCartridge)
        // Behind an open procedure, the procedure's own sheet shows the modal.
        .modifier(FillAlertModal(model: model, active: flow == nil))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                // As Tandem's: with insulin stopped, Done offers to resume it; otherwise it leaves.
                Button("Done") { if model.insulinStopped { offerResume = true } else { dismiss() } }
            }
        }
        .sheet(item: $flow) { which in
            NavigationStack {
                CartridgeStepsView(model: model, flow: which) { finished in
                    flow = nil
                    if let finished { message = finished }
                }
            }
        }
        .confirmationDialog(
            stopFirst?.title ?? "", isPresented: .init(get: { stopFirst != nil }, set: { if !$0 { stopFirst = nil } }),
            titleVisibility: .visible, presenting: stopFirst
        ) { which in
            Button("Yes") {
                Task {
                    let result = await model.stopInsulin()
                    message = result
                    if result == PumpTherapyCopy.stopped { flow = which }
                }
            }
            Button("No", role: .cancel) {}
        } message: { which in
            Text(PumpTherapyCopy.stopToContinue(which.title))
        }
        .confirmationDialog(PumpTherapyCopy.resumeInsulin, isPresented: $offerResume, titleVisibility: .visible) {
            Button("Yes") {
                Task {
                    let result = await model.resumeInsulin(afterCartridge: true)
                    message = [result.title, result.message].compactMap { $0 }.joined(separator: "\n")
                }
            }
            Button("No", role: .cancel) { message = PumpTherapyCopy.testBG }
        } message: {
            Text(PumpTherapyCopy.resumeInsulinMessage)
        }
    }

    /// As Tandem's: a step opens at once with insulin stopped, and asks to stop it first while it delivers.
    private func open(_ which: Flow) async {
        switch await model.deliveringTherapy() {
        case .some(false): flow = which
        case .some(true): stopFirst = which
        case nil: message = PumpTherapyCopy.stepFailed
        }
    }
}

/// One procedure's steps, each moving on when the pump says so.
private struct CartridgeStepsView: View {
    @Bindable var model: AppModel
    let flow: LoadCartridgeView.Flow
    let done: (String?) -> Void

    enum Step {
        case disconnect, preparing, removeInstall, detecting, changed
        case connectTubing, pressAndHold, filling, fillingStopped, insertSet
        case cannulaAmount, cannulaFilling, cannulaFilled
    }

    @State private var step: Step?
    @State private var confirmDisconnected = false
    @State private var cannulaUnits = CannulaFill.defaultUnits
    @State private var failed = false

    var body: some View {
        let current = step ?? first
        VStack(alignment: .leading, spacing: 16) {
            Text(title(current)).font(.title2).fontWeight(.semibold)
            if let body = text(current) { Text(body) }
            if current == .cannulaAmount {
                Stepper(
                    "\(PumpTherapyCopy.fillAmount): \(cannulaUnits, specifier: "%.1f") u", value: $cannulaUnits,
                    in: CannulaFill.range, step: 0.1)
            }
            if [.preparing, .detecting, .filling, .cannulaFilling].contains(current) { ProgressView() }
            if failed { Text(PumpTherapyCopy.stepFailed).foregroundStyle(.orange) }
            Spacer()
            buttons(current)
        }
        .padding()
        .navigationTitle(flow.title)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } } }
        .modifier(FillAlertModal(model: model, active: true))
        .onChange(of: model.cartridgeProgress) { _, reports in follow(reports, at: current) }
        .confirmationDialog(
            PumpTherapyCopy.disconnectTitle, isPresented: $confirmDisconnected, titleVisibility: .visible
        ) {
            Button("Yes") { send(.startFillTubing, then: .pressAndHold) }
            Button("No", role: .cancel) {}
        } message: {
            Text(PumpTherapyCopy.disconnectedQuestion)
        }
    }

    private var first: Step {
        switch flow {
        case .change: return .disconnect
        case .tubing: return .connectTubing
        case .cannula: return .cannulaAmount
        }
    }

    @ViewBuilder private func buttons(_ current: Step) -> some View {
        switch current {
        case .disconnect: Button("Continue") { send(.startChange, then: .preparing) }.buttonStyle(.borderedProminent)
        case .removeInstall: Button("Continue") { send(.load, then: .detecting) }.buttonStyle(.borderedProminent)
        case .changed: Button("Continue") { done(PumpTherapyCopy.cartridgeChanged) }.buttonStyle(.borderedProminent)
        case .connectTubing: Button("Continue") { confirmDisconnected = true }.buttonStyle(.borderedProminent)
        case .fillingStopped:
            HStack {
                Button("No") { send(.startFillTubing, then: .pressAndHold) }.buttonStyle(.bordered)
                Button("Yes") { send(.finishFillTubing, then: .insertSet) }.buttonStyle(.borderedProminent)
            }
        case .insertSet: Button("Finish") { done(PumpTherapyCopy.mayFillCannula) }.buttonStyle(.borderedProminent)
        case .cannulaAmount:
            Button("Start") { send(.fillCannula(units: cannulaUnits), then: .cannulaFilling) }
                .buttonStyle(.borderedProminent)
        case .cannulaFilled:
            // Tandem's Mobi app offers the site change reminder here.
            if model.offersPumpAlerts { NavigationLink(PumpAlertsCopy.siteOffer) { SiteReminderView(model: model) } }
            Button("Finish") { done(PumpTherapyCopy.cannulaFilledResume) }.buttonStyle(.borderedProminent)
        case .preparing, .detecting, .pressAndHold, .filling, .cannulaFilling: EmptyView()
        }
    }

    private func send(_ write: CartridgeStep, then next: Step) {
        failed = false
        Task {
            guard await model.cartridgeStep(write) else {
                failed = true
                return
            }
            step = next
            // The pump may have reported the step's progress before its answer reached this task.
            follow(model.cartridgeProgress, at: next)
        }
    }

    /// The pump's reports move the step on, as Tandem's Mobi app's do.
    private func follow(_ reports: [CartridgeProgress], at current: Step) {
        guard let last = reports.last else { return }
        switch (current, last) {
        case (.preparing, .readyForCartridge): step = .removeInstall
        case (.detecting, .cartridgeDetected(let percent)) where percent >= 100: step = .changed
        case (.pressAndHold, .tubingFilling(true)), (.fillingStopped, .tubingFilling(true)): step = .filling
        case (.filling, .tubingFilling(false)): step = .fillingStopped
        case (.cannulaFilling, .cannulaFilled): step = .cannulaFilled
        default: break
        }
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .disconnect: return PumpTherapyCopy.disconnectTitle
        case .preparing: return PumpTherapyCopy.preparing
        case .removeInstall: return PumpTherapyCopy.removeInstallTitle
        case .detecting: return PumpTherapyCopy.detecting
        case .changed: return PumpTherapyCopy.cartridgeChanged
        case .connectTubing: return PumpTherapyCopy.connectTubingTitle
        case .pressAndHold: return PumpTherapyCopy.fillTubing
        case .filling, .cannulaFilling: return PumpTherapyCopy.filling
        case .fillingStopped: return PumpTherapyCopy.fillingStopped
        case .insertSet: return PumpTherapyCopy.insertSetTitle
        case .cannulaAmount: return PumpTherapyCopy.fillCannula
        case .cannulaFilled: return PumpTherapyCopy.cannulaFilled
        }
    }

    private func text(_ step: Step) -> String? {
        switch step {
        case .disconnect: return PumpTherapyCopy.disconnectBody
        case .removeInstall: return PumpTherapyCopy.removeInstallBody
        case .connectTubing: return PumpTherapyCopy.connectTubingBody
        case .pressAndHold: return PumpTherapyCopy.pressAndHold
        case .filling: return PumpTherapyCopy.fillingBody
        case .fillingStopped: return PumpTherapyCopy.seeDrops
        case .insertSet: return PumpTherapyCopy.insertSetBody
        case .cannulaAmount: return PumpTherapyCopy.cannulaAmount
        case .preparing, .detecting, .changed, .cannulaFilling, .cannulaFilled: return nil
        }
    }
}

/// The fill's two modals, as Tandem's app has them: the pump's prime-limit pause and an incomplete tubing
/// fill, each acknowledged on the phone by its OK. One the pump doesn't take says so and comes back, as Tandem's
/// does.
private struct FillAlertModal: ViewModifier {
    @Bindable var model: AppModel
    let active: Bool
    @State private var acknowledging = false
    @State private var failed = false

    func body(content: Content) -> some View {
        let alert = model.fillAlert
        content
            .safeAreaInset(edge: .bottom) {
                if failed { Text(PumpTherapyCopy.stepFailed).font(.footnote).foregroundStyle(.orange).padding() }
            }
            .alert(
                alert.flatMap(FillAlert.init)?.title ?? "",
                isPresented: Binding(get: { active && alert != nil && !acknowledging }, set: { _ in }),
                presenting: alert
            ) { shown in
                Button("OK") { acknowledge(shown) }
            } message: { shown in
                Text(FillAlert(shown)?.message ?? "")
            }
    }

    private func acknowledge(_ alert: PumpAlert) {
        acknowledging = true
        failed = false
        Task {
            failed = !(await model.acknowledgeFillAlert(alert))
            acknowledging = false
        }
    }
}
