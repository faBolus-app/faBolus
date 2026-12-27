import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// Pump › Change cartridge: the whole change in five steps, one after the other, or one step on its own. The pump gets
/// the same commands either way, each only with insulin stopped, and leaving with insulin stopped asks about it.
struct ChangeCartridgeView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var running: Run?
    @State private var stopFirst: CartridgeFlow?
    @State private var offerResume = false
    @State private var leaveUnread = false
    /// A step ran since the page opened, so insulin may be stopped without the user having meant to leave it so.
    @State private var ranStep = false
    @State private var asking = false
    @State private var message: String?

    /// One run of the steps, from where the pump is.
    private struct Run: Identifiable {
        let flow: CartridgeFlow
        let start: CartridgeStepsView.Step
        /// The pump is part way through already.
        var partWay = false
        var id: String { "\(flow)" }
    }

    var body: some View {
        Form {
            Section {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, title in
                    Label(title, systemImage: "\(index + 1).circle")
                }
                Button {
                    Task { await open(.whole) }
                } label: {
                    Text(PumpTherapyCopy.start).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(asking || model.therapyWriteUnderWay || model.pump.link != .connected)
            } footer: {
                Text(message ?? PumpTherapyCopy.haveReady)
            }
            Section(PumpTherapyCopy.oneStepOnly) {
                ForEach([CartridgeFlow.change, .tubing, .cannula], id: \.self) { flow in
                    Button {
                        Task { await open(flow) }
                    } label: {
                        Text(flow.title)
                    }
                }
                .disabled(asking || model.therapyWriteUnderWay || model.pump.link != .connected)
            }
            // The site change reminder is set where a site change happens: the same setting as on the pump's reminders.
            if model.offersPumpAlerts { Section { PageRow("Site reminder", .siteReminder) } }
        }
        .navigationTitle(PumpTherapyCopy.changeTitle)
        // Behind an open procedure, the procedure's own sheet shows the modal.
        .modifier(FillAlertModal(model: model, active: running == nil))
        .navigationBarBackButtonHidden(asksOnLeaving)
        .toolbar {
            if asksOnLeaving {
                ToolbarItem(placement: .topBarLeading) {
                    BackButton { Task { await leave() } }.disabled(asking || model.therapyWriteUnderWay)
                }
            }
        }
        .sheet(item: $running) { run in
            NavigationStack {
                CartridgeStepsView(model: model, flow: run.flow, start: run.start, partWay: run.partWay) { finished in
                    running = nil
                    if let finished { message = finished }
                }
            }
        }
        .alert(
            stopFirst?.title ?? "",
            isPresented: .init(get: { stopFirst != nil }, set: { if !$0 { stopFirst = nil } }), presenting: stopFirst
        ) { flow in
            Button(PumpTherapyCopy.stopInsulin, role: .destructive) {
                Task {
                    let result = await model.stopInsulin()
                    message = result
                    if result == PumpTherapyCopy.stopped { run(flow, from: flow.first) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(PumpTherapyCopy.stopToContinue)
        }
        .alert(PumpTherapyCopy.stillStopped, isPresented: $offerResume) {
            Button(PumpTherapyCopy.resumeInsulin) {
                Task { message = await model.resumeInsulin(afterCartridge: true).message }
            }
            Button(PumpTherapyCopy.leaveStopped, role: .cancel) { dismiss() }
        } message: {
            Text(PumpTherapyCopy.resumeInsulinMessage)
        }
        .alert(PumpTherapyCopy.leaveTitle, isPresented: $leaveUnread) {
            Button(PumpTherapyCopy.leave) { dismiss() }
            Button(PumpTherapyCopy.stay, role: .cancel) {}
        } message: {
            Text(PumpTherapyCopy.leaveUnread)
        }
    }

    static let steps = [
        PumpTherapyCopy.stopInsulin, PumpTherapyCopy.changeCartridge, PumpTherapyCopy.fillTubing,
        PumpTherapyCopy.fillCannula, PumpTherapyCopy.resumeInsulin
    ]

    private var asksOnLeaving: Bool { ranStep || model.insulinStopped }

    /// Leaving with insulin stopped offers to resume it. Asked of the pump now: a reading from before the procedure, or
    /// none, would leave insulin stopped unawares. A pump that doesn't answer never keeps the user here.
    private func leave() async {
        asking = true
        defer { asking = false }
        switch await model.readInsulinStopped() {
        case true?: offerResume = true
        case false?: dismiss()
        case nil: leaveUnread = true
        }
    }

    private func run(_ flow: CartridgeFlow, from start: CartridgeStepsView.Step, partWay: Bool = false) {
        ranStep = true
        running = Run(flow: flow, start: start, partWay: partWay)
    }

    /// A procedure the pump is part way through carries on from where it is, whichever was tapped; otherwise the steps
    /// open with insulin stopped, and while it delivers the whole change starts by stopping it and one step asks to.
    private func open(_ flow: CartridgeFlow) async {
        asking = true
        defer { asking = false }
        message = nil
        if let procedure = await model.readLoadProcedure(), let at = CartridgeStepsView.resume(procedure) {
            run(flow == .whole ? .whole : at.flow, from: at.step, partWay: true)
            return
        }
        switch await model.deliveringTherapy() {
        case .some(false): run(flow, from: flow.first)
        case .some(true) where flow == .whole: run(.whole, from: .stopInsulin)
        case .some(true): stopFirst = flow
        case nil:
            message = (model.pump.link == .connected ? CartridgeStepProblem.noAnswer : .notConnected).message
        }
    }
}

/// The whole change, or one part of it.
enum CartridgeFlow: Hashable {
    case whole, change, tubing, cannula

    var title: String {
        switch self {
        case .whole: return PumpTherapyCopy.changeTitle
        case .change: return PumpTherapyCopy.changeCartridge
        case .tubing: return PumpTherapyCopy.fillTubing
        case .cannula: return PumpTherapyCopy.fillCannula
        }
    }

    /// Where it starts once insulin is stopped.
    var first: CartridgeStepsView.Step {
        switch self {
        case .whole, .change: return .disconnect
        case .tubing: return .connectTubing
        case .cannula: return .cannulaAmount
        }
    }
}

/// The steps, each moving on when the pump says so. The last one says that insulin is still stopped and resumes it.
struct CartridgeStepsView: View {
    @Bindable var model: AppModel
    let flow: CartridgeFlow
    /// Where to start: the flow's first step, or where the pump already is.
    let start: Step
    let done: (String?) -> Void
    /// How many seconds without a report from the pump, after a lost connection, before it is asked where it is.
    let quietSeconds: Int
    /// Each step the page comes to, for tests.
    let onStep: (Step) -> Void

    enum Step {
        case stopInsulin
        case disconnect, preparing, removeInstall, detecting, changed
        case connectTubing, pressAndHold, filling, fillingStopped
        case cannulaAmount, cannulaFilling
        case finish
    }

    @State private var step: Step
    @State private var cannulaUnits = CannulaFill.defaultUnits
    /// What went wrong with the last button, said above the buttons.
    @State private var problem: String?
    /// A step is waiting for the pump's answer: no button sends another.
    @State private var sending = false
    /// The step a write whose answer didn't come would have led to: until the pump's reports or state say where it is,
    /// nothing offers that write again.
    @State private var unconfirmed: (write: CartridgeStep, next: Step)?
    @State private var notKnown: String?
    /// The connection went while the pump was doing a step, so its reports may have been missed: it is asked where it is
    /// once it is back.
    @State private var lostTrack = false
    /// The pump's lost connections this page has taken in. The connection alone doesn't say: one lost and back before
    /// the page is drawn again, as with the phone locked, looks as if it never went.
    @State private var lossesSeen: Int
    /// The pump is being asked where it is after a lost connection. Leaving stays possible meanwhile.
    @State private var catchingUp = false
    @State private var confirmLeave = false
    /// The pump has been moved from where it was (or was part way already): leaving asks first.
    @State private var moved: Bool
    /// What this run finished, listed at the end.
    @State private var finished: [String] = []
    @State private var refusal: ResumeRefusal?

    init(
        model: AppModel, flow: CartridgeFlow, start: Step, partWay: Bool = false, finished: [String] = [],
        quietSeconds: Int = 15, onStep: @escaping (Step) -> Void = { _ in }, done: @escaping (String?) -> Void
    ) {
        self.quietSeconds = quietSeconds
        self.onStep = onStep
        self.model = model
        self.flow = flow
        self.start = start
        self.done = done
        _step = State(initialValue: start)
        _lossesSeen = State(initialValue: model.pumpLinkLosses)
        _moved = State(initialValue: partWay)
        _finished = State(initialValue: finished)
    }

    /// The part and step to carry on from, for where the pump is.
    static func resume(_ procedure: LoadProcedure) -> (flow: CartridgeFlow, step: Step)? {
        switch procedure {
        case .changingCartridge: return (.change, .removeInstall)
        case .cartridgeLoaded: return (.tubing, .connectTubing)
        case .fillingTubing(let stopped): return (.tubing, stopped ? .fillingStopped : .pressAndHold)
        case .none: return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if flow == .whole {
                    ProgressView(value: Double(Self.number(step) - 1), total: 5).accessibilityHidden(true)
                    Text("Step \(Self.number(step)) of 5").font(.subheadline).foregroundStyle(.secondary)
                }
                Text(Self.title(step)).font(.title.bold()).accessibilityAddTraits(.isHeader)
                if !lostSight { content } else if lostTrack { lostConnection }
                if let problem { Text(problem).foregroundStyle(.orange) }
                if unconfirmed != nil { Text(notKnown ?? PumpTherapyCopy.unconfirmed).foregroundStyle(.orange) }
                // Not then: a drawing of the button held down would say the opposite of the words.
                if !lostSight { picture.frame(maxWidth: .infinity).padding(.top, 8) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if let pending = unconfirmed {
                    notKnownButtons(pending.write)
                } else {
                    buttons.disabled(sending || model.therapyWriteUnderWay)
                }
            }
            .controlSize(.large).padding()
        }
        .navigationTitle(flow.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(PumpTherapyCopy.leave) { if moved { confirmLeave = true } else { done(nil) } }
                    .disabled(sending)
            }
        }
        .interactiveDismissDisabled(sending || moved)
        .modifier(FillAlertModal(model: model, active: true))
        .onChange(of: model.pump.link, initial: true) { catchUp() }
        .onChange(of: model.pumpLinkLosses) { catchUp() }
        .onChange(of: step) { onStep(step) }
        .onChange(of: model.cartridgeProgress) { _, reports in follow(reports, at: unconfirmed?.next ?? step) }
        .alert(PumpTherapyCopy.leaveTitle, isPresented: $confirmLeave) {
            Button(PumpTherapyCopy.leave, role: .destructive) { done(PumpTherapyCopy.stillStopped) }
            Button(PumpTherapyCopy.stay, role: .cancel) {}
        } message: {
            Text(Self.leaveBody(step))
        }
    }

    // MARK: What each step says

    /// The pump was doing this step when the connection went, and where it got to isn't known: nothing says or shows
    /// that it still goes on.
    private var lostSight: Bool { Self.pumpIsDoing(step) != nil && (lostTrack || unconfirmed != nil) }

    /// In place of a step the pump was doing when the connection went. A fill needs the button let go first.
    private var lostConnection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.pump.link == .connected {
                waiting(PumpTherapyCopy.checkingPump)
            } else {
                warning(PumpTherapyCopy.connectionLost)
                switch step {
                case .pressAndHold, .filling: Text(PumpTherapyCopy.connectionLostFilling)
                case .cannulaFilling: Text(PumpTherapyCopy.connectionLostCannula)
                default: Text(PumpTherapyCopy.connectionLostBody)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .stopInsulin: Text(PumpTherapyCopy.stopStepBody)
        case .disconnect:
            // Said before the cartridge moves, not only before the tubing fill.
            warning(PumpTherapyCopy.setOffWarning)
            Text(PumpTherapyCopy.disconnectBody)
        case .preparing: waiting(PumpTherapyCopy.preparing)
        case .removeInstall:
            // A change left part way opens here, past the step that says it.
            if start == .removeInstall { warning(PumpTherapyCopy.setOffWarning) }
            Text(PumpTherapyCopy.removeInstallBody)
        case .detecting: waiting(PumpTherapyCopy.detecting)
        case .changed: Label(PumpTherapyCopy.cartridgeChanged, systemImage: "checkmark.circle.fill")
        case .connectTubing:
            // Before anything else on the step: a fill with the set on pushes insulin into the body.
            warning(PumpTherapyCopy.setOffWarning)
            Text(PumpTherapyCopy.connectTubingBody)
        case .pressAndHold:
            Text(PumpTherapyCopy.pressAndHold)
            waiting(PumpTherapyCopy.waitingForButton)
        case .filling:
            Text(PumpTherapyCopy.fillingBody)
            waiting(PumpTherapyCopy.filling)
        case .fillingStopped: Text(PumpTherapyCopy.seeDrops)
        case .cannulaAmount:
            warning(PumpTherapyCopy.setOnWarning)
            Stepper(value: $cannulaUnits, in: CannulaFill.range, step: 0.1) {
                LabeledContent(PumpTherapyCopy.fillAmount) {
                    Text("\(cannulaUnits, specifier: "%.1f") U").font(.title3.bold())
                }
            }
            if flow == .whole { Text(PumpTherapyCopy.steelNeedle).foregroundStyle(.secondary) }
        case .cannulaFilling: waiting(PumpTherapyCopy.filling)
        case .finish: finish
        }
    }

    /// What the step looks like, under its words, which say all of it: VoiceOver passes over the drawing. It never shows
    /// where the real pump is.
    @ViewBuilder private var picture: some View {
        switch step {
        case .removeInstall: CartridgeStepPicture(.removeCartridge, .insertCartridge)
        case .connectTubing: CartridgeStepPicture(.connectTubing)
        case .pressAndHold, .filling: CartridgeStepPicture(.holdButton)
        case .fillingStopped: CartridgeStepPicture(.checkDrops)
        case .cannulaAmount:
            // The app can't know which kind of set it is, so both are shown, each by name.
            HStack(alignment: .top, spacing: 12) {
                setPicture(.placeSet, PumpTherapyCopy.separateTubing)
                setPicture(.placeJoinedSet, PumpTherapyCopy.joinedTubing)
            }
        case .cannulaFilling: CartridgeStepPicture(.fillCannula)
        case .stopInsulin, .disconnect, .preparing, .detecting, .changed, .finish: EmptyView()
        }
    }

    private func setPicture(_ figure: CartridgeStepFigure, _ name: String) -> some View {
        VStack(spacing: 4) {
            CartridgeStepPicture(figure)
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var finish: some View {
        Label {
            Text(PumpTherapyCopy.stillStopped)
        } icon: {
            StatusFigure.insulinStopped.symbol
        }
        .foregroundStyle(AppTheme.low)
        ForEach(finished, id: \.self) {
            Label($0, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
        }
        Text(PumpTherapyCopy.testBG)
        if model.offersPumpAlerts { NavigationLink(PumpAlertsCopy.siteOffer) { SiteReminderView(model: model) } }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.headline)
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Buttons, each saying what it does

    @ViewBuilder private var buttons: some View {
        switch step {
        case .stopInsulin: main(PumpTherapyCopy.stopInsulin) { stopInsulin() }
        case .disconnect: main(PumpTherapyCopy.setIsOff) { send(.startChange, then: .preparing) }
        case .removeInstall: main(PumpTherapyCopy.newCartridgeIn) { send(.load, then: .detecting) }
        case .changed:
            main(PumpTherapyCopy.fillTubing) { step = .connectTubing }
            if flow != .whole { other(PumpTherapyCopy.leaveStopped) { done(PumpTherapyCopy.stillStopped) } }
        case .connectTubing: main(PumpTherapyCopy.setIsOff) { send(.startFillTubing, then: .pressAndHold) }
        case .fillingStopped:
            main(PumpTherapyCopy.dripping) { send(.finishFillTubing, then: flow == .whole ? .cannulaAmount : .finish) }
            other(PumpTherapyCopy.notDripping) { send(.startFillTubing, then: .pressAndHold) }
        case .cannulaAmount:
            main(PumpTherapyCopy.setIsOn(cannulaUnits)) {
                send(.fillCannula(units: cannulaUnits), then: .cannulaFilling)
            }
            if flow == .whole { other(PumpTherapyCopy.skipStep) { step = .finish } }
        case .finish:
            switch refusal {
            case .tubingNotFilled:
                main(PumpTherapyCopy.fillTubing) { redo(.connectTubing) }
            case .cartridgeNotInstalled:
                main(PumpTherapyCopy.changeCartridge) { redo(.disconnect) }
            case nil:
                main(PumpTherapyCopy.resumeInsulin) { resumeInsulin() }
            }
            other(PumpTherapyCopy.leaveStopped) { done(PumpTherapyCopy.stillStopped) }
        case .preparing, .detecting, .pressAndHold, .filling, .cannulaFilling: EmptyView()
        }
    }

    private func main(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
    }

    private func other(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(.bordered)
    }

    /// After a step whose answer didn't come: the pump's state says where it is, never a repeat of the step. A cannula
    /// fill can't be told from the pump's state, so it is only finished, never offered again.
    @ViewBuilder private func notKnownButtons(_ write: CartridgeStep) -> some View {
        if case .fillCannula = write {
            main("Continue") {
                unconfirmed = nil
                notKnown = nil
                step = .finish
                problem = PumpTherapyCopy.cannulaNotKnown
            }
        } else {
            main(PumpTherapyCopy.checkPump) { Task { await checkPump() } }.disabled(sending)
        }
    }

    // MARK: What each button does

    private func stopInsulin() {
        guard !sending else { return }
        problem = nil
        sending = true
        Task {
            let result = await model.stopInsulin()
            sending = false
            if result == PumpTherapyCopy.stopped {
                moved = true
                step = .disconnect
            } else {
                // A stop may be sent again: it is the safe direction, and one that did go changes nothing.
                problem = result
            }
        }
    }

    private func resumeInsulin() {
        guard !sending else { return }
        problem = nil
        sending = true
        Task {
            let result = await model.resumeInsulin(afterCartridge: true)
            sending = false
            if result.refusal == nil, result.message == PumpTherapyCopy.resumedTestBG {
                done(result.message)
            } else {
                refusal = result.refusal
                problem = result.message
            }
        }
    }

    /// Goes back to the step the pump says is missing.
    private func redo(_ missing: Step) {
        refusal = nil
        problem = nil
        step = missing
    }

    private func send(_ write: CartridgeStep, then next: Step) {
        guard !sending else { return }
        problem = nil
        // Only a connection lost from here on can hide this step's reports.
        lostTrack = model.pump.link != .connected
        lossesSeen = model.pumpLinkLosses
        sending = true
        Task {
            let outcome = await model.cartridgeStep(write)
            sending = false
            switch outcome {
            case .accepted:
                moved = true
                go(to: next)
                // The pump may have reported the step's progress before its answer reached this task.
                follow(model.cartridgeProgress, at: next)
            case .unconfirmed:
                moved = true
                notKnown = nil
                unconfirmed = (write, next)
                follow(model.cartridgeProgress, at: next)
            case .refused, .notSent:
                problem = (model.cartridgeStepProblem ?? .refused(nil)).message
            }
            catchUp()
        }
    }

    /// The step the pump is doing on its own while the page waits for its reports, or nil when the page waits for the
    /// user.
    static func pumpIsDoing(_ step: Step) -> CartridgeStep? {
        switch step {
        case .preparing: return .startChange
        case .detecting: return .load
        case .pressAndHold, .filling: return .startFillTubing
        case .cannulaFilling: return .fillCannula(units: 0)
        default: return nil
        }
    }

    /// Follows the connection: once it is back after it went during a step, the pump is asked where it is. A cannula
    /// fill can't be told from the pump's state, so that one is only said not to be known. No step is sent again.
    private func catchUp() {
        if lossesSeen != model.pumpLinkLosses {
            lossesSeen = model.pumpLinkLosses
            lostTrack = true
        }
        guard model.pump.link == .connected else {
            lostTrack = true
            return
        }
        guard lostTrack, !sending, !catchingUp else { return }
        guard let write = Self.pumpIsDoing(step) else {
            lostTrack = false
            return
        }
        if case .fillCannula = write {
            unconfirmed = (write, step)
            notKnown = PumpTherapyCopy.cannulaNotKnown
            lostTrack = false
            return
        }
        let waitingOn = step
        let losses = model.pumpLinkLosses
        catchingUp = true
        Task {
            // Its state names the stage it is at, not that the stage is done, so its own report comes first.
            if waitingOn == .preparing || waitingOn == .detecting { await hearFromPump(during: waitingOn) }
            // Just back, the pump may not answer the first time.
            var found = await askWhereItIs(from: waitingOn)
            for _ in 0..<3 where !found && model.pump.link == .connected {
                try? await Task.sleep(for: .seconds(2))
                found = await askWhereItIs(from: waitingOn)
            }
            catchingUp = false
            // Gone again: it is asked when it is next back.
            guard model.pump.link == .connected else { return }
            // Gone and back meanwhile: what it said may be from before that.
            guard model.pumpLinkLosses == losses else { return catchUp() }
            lostTrack = false
            // It didn't say, and no report moved the page on: the page offers to ask again.
            if !found, step == waitingOn {
                unconfirmed = (write, waitingOn)
                notKnown = PumpTherapyCopy.stepNotKnown
            }
        }
    }

    /// Waits while the pump may still be reporting on `waitingOn`: until the page moves on, the connection goes, or the
    /// pump has been quiet for `quietSeconds`.
    private func hearFromPump(during waitingOn: Step) async {
        var heard = model.cartridgeProgress.count
        var quiet = 0
        while quiet < quietSeconds, step == waitingOn, model.pump.link == .connected {
            try? await Task.sleep(for: .seconds(1))
            quiet = model.cartridgeProgress.count == heard ? quiet + 1 : 0
            heard = model.cartridgeProgress.count
        }
    }

    private func checkPump() async {
        sending = true
        let found = await askWhereItIs(from: step)
        sending = false
        if !found { notKnown = PumpTherapyCopy.stepNotKnown }
        catchUp()
    }

    /// Moves to where the pump says it is; false when it doesn't say. A page the pump's own reports moved on from
    /// `asked` stays where they put it: they are newer than this answer.
    private func askWhereItIs(from asked: Step) async -> Bool {
        guard step == asked else { return true }
        let procedure = await model.readLoadProcedure()
        guard step == asked else { return true }
        guard let procedure, let at = Self.resume(procedure) else { return false }
        unconfirmed = nil
        notKnown = nil
        // Not paused, and the button was down before: it is let go next, not pressed.
        step = at.step == .pressAndHold && asked == .filling ? .filling : at.step
        return true
    }

    /// The pump's reports move the step on. One that follows a step whose answer didn't come shows the pump took it.
    private func follow(_ reports: [CartridgeProgress], at current: Step) {
        guard let last = reports.last, let next = Self.next(after: current, last) else { return }
        // The step whose answer didn't come was reached after all, so what it finishes is listed too.
        if let pending = unconfirmed?.next { go(to: pending) }
        unconfirmed = nil
        notKnown = nil
        if model.pump.link == .connected { lostTrack = false }
        go(to: next)
    }

    static func next(after current: Step, _ report: CartridgeProgress) -> Step? {
        switch (current, report) {
        case (.preparing, .readyForCartridge): return .removeInstall
        case (.detecting, .cartridgeDetected(let percent)) where percent >= 100: return .changed
        case (.pressAndHold, .tubingFilling(true)), (.fillingStopped, .tubingFilling(true)): return .filling
        case (.filling, .tubingFilling(false)): return .fillingStopped
        case (.cannulaFilling, .cannulaFilled): return .finish
        default: return nil
        }
    }

    /// Moves to `next`, noting what the step before it finished.
    private func go(to next: Step) {
        let ended: String? =
            switch (step, next) {
            case (.detecting, .changed): PumpTherapyCopy.cartridgeChanged
            case (.fillingStopped, .cannulaAmount), (.fillingStopped, .finish): PumpTherapyCopy.tubingFilled
            case (.cannulaFilling, .finish): PumpTherapyCopy.cannulaFilled
            default: nil
            }
        if let ended, !finished.contains(ended) { finished.append(ended) }
        step = next
    }

    /// What leaving here means: a part under way carries on from where the pump is; between two, the next is named.
    static func leaveBody(_ step: Step) -> String {
        switch step {
        case .preparing, .removeInstall, .detecting, .pressAndHold, .filling, .fillingStopped:
            return PumpTherapyCopy.leaveBody
        case .changed, .connectTubing: return PumpTherapyCopy.leaveBefore(PumpTherapyCopy.fillTubing)
        case .cannulaAmount: return PumpTherapyCopy.leaveBefore(PumpTherapyCopy.fillCannula)
        case .stopInsulin, .disconnect, .cannulaFilling, .finish: return PumpTherapyCopy.leaveBefore(nil)
        }
    }

    /// Which of the five steps it is part of.
    static func number(_ step: Step) -> Int {
        switch step {
        case .stopInsulin: return 1
        case .disconnect, .preparing, .removeInstall, .detecting, .changed: return 2
        case .connectTubing, .pressAndHold, .filling, .fillingStopped: return 3
        case .cannulaAmount, .cannulaFilling: return 4
        case .finish: return 5
        }
    }

    static func title(_ step: Step) -> String {
        switch step {
        case .stopInsulin: return PumpTherapyCopy.stopInsulin
        case .disconnect: return PumpTherapyCopy.disconnectTitle
        case .removeInstall: return PumpTherapyCopy.removeInstallTitle
        case .preparing, .detecting, .changed: return PumpTherapyCopy.changeCartridge
        case .connectTubing, .pressAndHold, .filling, .fillingStopped: return PumpTherapyCopy.fillTubing
        case .cannulaAmount, .cannulaFilling: return PumpTherapyCopy.fillCannula
        case .finish: return PumpTherapyCopy.resumeInsulin
        }
    }
}
