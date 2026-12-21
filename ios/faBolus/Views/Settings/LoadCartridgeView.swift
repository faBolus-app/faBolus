import PhoneApp
import SwiftUI
import faBolusCore

/// Stop and resume insulin, as the first row of Tandem's Mobi app's Actions tab, for a pump with no screen of its
/// own.
struct InsulinSection: View {
    @Bindable var model: AppModel
    /// What the dialog asks, fixed when it opens: true to restart, false to stop. A read that lands while it
    /// is open can't turn the user's "Yes" into the other write.
    @State private var asking: Bool?
    @State private var message: (title: String?, text: String)?

    var body: some View {
        Section {
            // Not read recently: Stop is still offered, the safe direction, never a restart on an old reading.
            // A stop is never held back by another write under way; a restart is.
            let state = model.insulinState
            Button(state == true ? InsulinCopy.resume : InsulinCopy.stop) {
                asking = state ?? false
            }
            .foregroundStyle(state == true ? Color.green : Color.red)
            .disabled(model.pump.link != .connected || (state == true && model.therapyWriteUnderWay))
            if state == nil { Text(PumpTherapyCopy.insulinNotRead).font(.footnote).foregroundStyle(.secondary) }
            if let message {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = message.title { Text(title).font(.footnote).fontWeight(.semibold) }
                    Text(message.text).font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(
            asking == true ? InsulinCopy.resume : InsulinCopy.stop,
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
            titleVisibility: .visible, presenting: asking
        ) { resume in
            Button("Yes", role: resume ? nil : .destructive) { act(resume: resume) }
            Button("No", role: .cancel) {}
        } message: { resume in
            Text(resume ? PumpTherapyCopy.resumeInsulinMessage : PumpTherapyCopy.stopInsulinMessage)
        }
    }

    private func act(resume: Bool) {
        Task {
            if resume {
                let result = await model.resumeInsulin()
                message = (result.title, result.message)
            } else {
                message = (nil, await model.stopInsulin())
            }
        }
    }
}

/// The Actions tab's names for stopping and resuming insulin, as Tandem's Mobi app words them.
enum InsulinCopy {
    static let stop = "Stop insulin"
    static let resume = "Resume insulin"
}

/// The cartridge menu and its steps, as Tandem's Mobi app runs them: change the cartridge, fill the tubing, fill the cannula,
/// each only with insulin stopped, then the offer to resume.
struct LoadCartridgeView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var flow: Flow?
    /// The step a procedure the pump is part way through carries on from (`LoadProcedure`).
    @State private var resumeAt: CartridgeStepsView.Step?
    @State private var stopFirst: Flow?
    @State private var offerResume = false
    @State private var message: String?

    enum Flow: String, Identifiable {
        case change, tubing, cannula
        var id: String { rawValue }
        /// Tandem's Mobi app's name for the step.
        var title: String {
            switch self {
            case .change: return "Change cartridge"
            case .tubing: return "Fill tubing"
            case .cannula: return "Fill cannula"
            }
        }
        /// The step as `PumpTherapyCopy.stopToContinue` knows it.
        var step: String {
            switch self {
            case .change: return PumpTherapyCopy.changeCartridge
            case .tubing: return PumpTherapyCopy.fillTubing
            case .cannula: return PumpTherapyCopy.fillCannula
            }
        }
    }

    static let title = "Load cartridge"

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
                // After the fills, as Tandem's Mobi app lists it: the site change reminder is set where a site
                // change happens. The same setting as on the pump alerts screen.
                if model.offersPumpAlerts {
                    NavigationLink("Site reminder") { SiteReminderView(model: model) }
                }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
        }
        .navigationTitle(LoadCartridgeView.title)
        // Behind an open procedure, the procedure's own sheet shows the modal.
        .modifier(FillAlertModal(model: model, active: flow == nil))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                // As Tandem's: with insulin stopped, Done offers to resume it; otherwise it leaves. Asked of the pump
                // now: a reading from before the procedure, or none, would leave insulin stopped unawares.
                Button("Done") {
                    Task {
                        switch await model.readInsulinStopped() {
                        case true?: offerResume = true
                        case false?: dismiss()
                        case nil: message = PumpTherapyCopy.insulinNotRead
                        }
                    }
                }
                .disabled(model.therapyWriteUnderWay)
            }
        }
        .sheet(item: $flow) { which in
            NavigationStack {
                CartridgeStepsView(model: model, flow: which, start: resumeAt) { finished in
                    flow = nil
                    resumeAt = nil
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
            Text(PumpTherapyCopy.stopToContinue(which.step))
        }
        .confirmationDialog(InsulinCopy.resume, isPresented: $offerResume, titleVisibility: .visible) {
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

    /// As Tandem's: a procedure the pump is part way through carries on from where it is, whichever was tapped;
    /// otherwise a step opens at once with insulin stopped, and asks to stop it first while it delivers.
    private func open(_ which: Flow) async {
        if let procedure = await model.readLoadProcedure(),
            let resume = CartridgeStepsView.resume(procedure)
        {
            resumeAt = resume.step
            flow = resume.flow
            return
        }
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
    /// Where the pump already is, for a procedure it is part way through.
    let start: Step?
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
    /// A step is waiting for the pump's answer: no button sends another.
    @State private var sending = false
    /// The step a write whose answer didn't come would have led to: until the pump's reports or state say
    /// where it is, nothing offers that write again.
    @State private var unconfirmed: (write: CartridgeStep, next: Step)?
    @State private var notKnown: String?
    @State private var confirmLeave = false
    /// The pump has been moved from where it was (or was part way already): leaving asks first.
    @State private var moved = false

    /// The procedure and step to carry on from, for where the pump is, as Tandem's Mobi app maps it.
    static func resume(_ procedure: LoadProcedure) -> (flow: LoadCartridgeView.Flow, step: Step)? {
        switch procedure {
        case .changingCartridge: return (.change, .removeInstall)
        case .cartridgeLoaded: return (.tubing, .connectTubing)
        case .fillingTubing(let stopped): return (.tubing, stopped ? .fillingStopped : .pressAndHold)
        case .none: return nil
        }
    }

    var body: some View {
        let current = step ?? start ?? first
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
            if unconfirmed != nil { Text(notKnown ?? PumpTherapyCopy.unconfirmed).foregroundStyle(.orange) }
            Spacer()
            if let pending = unconfirmed {
                notKnownButtons(pending.write)
            } else {
                buttons(current).disabled(sending || model.therapyWriteUnderWay)
            }
        }
        .padding()
        .navigationTitle(flow.title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if mayLeaveQuietly(current) { done(nil) } else { confirmLeave = true } }
                    .disabled(sending)
            }
        }
        .interactiveDismissDisabled(sending || !mayLeaveQuietly(current))
        .modifier(FillAlertModal(model: model, active: true))
        .onChange(of: model.cartridgeProgress) { _, reports in follow(reports, at: unconfirmed?.next ?? current) }
        .onAppear { if start != nil { moved = true } }
        .confirmationDialog(PumpTherapyCopy.leaveTitle, isPresented: $confirmLeave, titleVisibility: .visible) {
            Button(PumpTherapyCopy.leave, role: .destructive) { done(nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(PumpTherapyCopy.leaveBody)
        }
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

    /// Nothing has moved the pump, or the procedure has reached a step it can be left at.
    private func mayLeaveQuietly(_ current: Step) -> Bool {
        !moved || [.changed, .insertSet, .cannulaFilled].contains(current)
    }

    private func send(_ write: CartridgeStep, then next: Step) {
        guard !sending else { return }
        failed = false
        sending = true
        Task {
            let outcome = await model.cartridgeStep(write)
            sending = false
            switch outcome {
            case .accepted:
                moved = true
                step = next
                // The pump may have reported the step's progress before its answer reached this task.
                follow(model.cartridgeProgress, at: next)
            case .unconfirmed:
                moved = true
                notKnown = nil
                unconfirmed = (write, next)
                follow(model.cartridgeProgress, at: next)
            case .refused, .notSent:
                failed = true
            }
        }
    }

    /// After a step whose answer didn't come: the pump's state says where it is, never a repeat of the step. A
    /// cannula fill can't be told from the pump's state, so it is only finished, never offered again.
    @ViewBuilder private func notKnownButtons(_ write: CartridgeStep) -> some View {
        if case .fillCannula = write {
            Button("Finish") { done(PumpTherapyCopy.cannulaNotKnown) }.buttonStyle(.borderedProminent)
        } else {
            Button(PumpTherapyCopy.checkPump) { Task { await checkPump() } }
                .buttonStyle(.borderedProminent).disabled(sending)
        }
    }

    private func checkPump() async {
        sending = true
        let procedure = await model.readLoadProcedure()
        sending = false
        guard let procedure, let resume = Self.resume(procedure) else {
            notKnown = PumpTherapyCopy.stepNotKnown
            return
        }
        unconfirmed = nil
        notKnown = nil
        step = resume.step
    }

    /// The pump's reports move the step on, as Tandem's Mobi app's do. One that follows a step whose answer
    /// didn't come shows the pump took it.
    private func follow(_ reports: [CartridgeProgress], at current: Step) {
        guard let last = reports.last else { return }
        let next: Step? =
            switch (current, last) {
            case (.preparing, .readyForCartridge): .removeInstall
            case (.detecting, .cartridgeDetected(let percent)) where percent >= 100: .changed
            case (.pressAndHold, .tubingFilling(true)), (.fillingStopped, .tubingFilling(true)): .filling
            case (.filling, .tubingFilling(false)): .fillingStopped
            case (.cannulaFilling, .cannulaFilled): .cannulaFilled
            default: nil
            }
        guard let next else { return }
        unconfirmed = nil
        notKnown = nil
        step = next
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .disconnect: return PumpTherapyCopy.disconnectTitle
        case .preparing: return PumpTherapyCopy.preparing
        case .removeInstall: return PumpTherapyCopy.removeInstallTitle
        case .detecting: return PumpTherapyCopy.detecting
        case .changed: return PumpTherapyCopy.cartridgeChanged
        case .connectTubing: return PumpTherapyCopy.connectTubingTitle
        case .pressAndHold: return LoadCartridgeView.Flow.tubing.title
        case .filling, .cannulaFilling: return PumpTherapyCopy.filling
        case .fillingStopped: return PumpTherapyCopy.fillingStopped
        case .insertSet: return PumpTherapyCopy.insertSetTitle
        case .cannulaAmount: return LoadCartridgeView.Flow.cannula.title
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
