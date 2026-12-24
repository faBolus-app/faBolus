import Alerts
import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The dashboard: the glucose ring, the status pills, the chart and the details, with the banners that need
/// the user above them.
struct DashboardView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var windowHours = 3
    @State private var chartHold = DashboardChartHold()
    private let windows = [3, 6, 12, 24]
    /// What the cancel line says at first (the snapshot of a cancel waiting).
    private let initialCancelMessage: String?

    init(model: AppModel, cancelMessage: String? = nil) {
        _model = Bindable(wrappedValue: model)
        initialCancelMessage = cancelMessage
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                let now = model.now
                let display = model.pumpDisplay(now: now)
                let plotted = chartHold.data(
                    DashboardChartData(
                        readings: model.glucoseHistory, iob: model.iobHistory, boluses: model.bolusMarkers,
                        deliveryChanges: model.deliveryChanges, now: now),
                    inBackground: scenePhase == .background)
                ScrollView {
                    VStack(spacing: 14) {
                        StatusRingView(
                            display: display, failoverSource: model.failoverSourceName,
                            bolusInProgress: bolusInProgress)
                        DashboardBanners(model: model, cancelMessage: initialCancelMessage)
                        // The chart right under the reading, as Tandem's app has it, so both fit on the first
                        // screen; then the pills, the one summary.
                        chart(plotted).padding(.horizontal)
                        StatusPillsView(display: display, order: model.settings.pillsOrder).padding(.horizontal)
                        if !model.settings.detailsOrder.isEmpty {
                            PumpDetailsCard(
                                display: display, order: model.settings.detailsOrder,
                                screenlessPump: model.showsPumpStateCard ? model : nil
                            )
                            .padding(.horizontal)
                        }
                        if model.settings.showStats {
                            StatsCardView(
                                history: plotted.readings, unit: model.settings.glucoseUnit,
                                showUnitLabels: model.settings.showGlucoseUnitLabels
                            )
                            .equatable()
                            .padding(.horizontal)
                        }
                    }
                    .padding(.vertical)
                }
            }
            .navigationTitle("faBolus")
            .navigationBarTitleDisplayMode(.inline)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility5)
    }

    private var bolusInProgress: Bool {
        if case .inProgress = model.display.bolusState?.value { return true }
        return false
    }

    @ViewBuilder private func chart(_ plotted: DashboardChartData) -> some View {
        @Bindable var settings = model.settings
        VStack(spacing: 6) {
            GlucoseChartView(
                readings: plotted.readings, iob: plotted.iob, boluses: plotted.boluses,
                deliveryChanges: plotted.deliveryChanges, windowHours: windowHours,
                showGlucose: settings.showGlucoseAxis, showIOB: settings.showIOBAxis,
                showBolusBars: settings.showBolusBars, showBasal: settings.showBasal,
                floor: settings.glucosePlotFloor, ceiling: settings.glucosePlotCeiling,
                style: settings.glucosePlotStyle, unit: settings.glucoseUnit,
                showUnitLabel: settings.showGlucoseUnitLabels, alertLevels: model.chartAlertLevels.map(\.mgdl),
                now: plotted.now
            )
            .equatable()
            Picker("Window", selection: $windowHours) {
                ForEach(windows, id: \.self) { Text("\($0)h").tag($0) }
            }
            .pickerStyle(.segmented)
            // One row when the four fit, two at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    Toggle("Glucose", isOn: $settings.showGlucoseAxis)
                    Toggle("IOB", isOn: $settings.showIOBAxis)
                    Toggle("Bolus", isOn: $settings.showBolusBars)
                    Toggle("Basal", isOn: $settings.showBasal)
                }
                VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        Toggle("Glucose", isOn: $settings.showGlucoseAxis)
                        Toggle("IOB", isOn: $settings.showIOBAxis)
                    }
                    HStack(spacing: 16) {
                        Toggle("Bolus", isOn: $settings.showBolusBars)
                        Toggle("Basal", isOn: $settings.showBasal)
                    }
                }
            }
            .font(.caption).toggleStyle(.button).controlSize(.small)
        }
        // The pump's CGM alert levels are read with their screens; the chart asks once when it is to draw them first.
        // Again once the pump connects: at launch the dashboard appears before it, and the read then goes nowhere.
        .task(id: [settings.showPumpCGMAlertLimits, model.pump.link == .connected]) {
            await model.readChartAlertLevelsIfNeeded()
        }
    }
}

/// The banners above the dashboard's pills, most important first: no pump, why the link stopped, an
/// unknown bolus outcome to confirm on the pump, notifications off, a bolus in progress or just finished,
/// and the pump's own alerts.
struct DashboardBanners: View {
    @Bindable var model: AppModel
    @State private var showPairing = false
    @State private var cancelMessage: String?
    /// Counts cancel taps, so only the latest tap's answer and timer change the message.
    @State private var cancelTaps = 0
    /// The bolus the last cancel tap named, when it named one.
    @State private var cancellingBolusId: Int?
    /// The bolus the last cancel went to, as the session named it.
    @State private var cancelTarget: Int?
    @State private var confirmingOnPump = false
    /// The unknown outcomes on record when "I checked the pump" was tapped: only these are confirmed.
    @State private var shownOutcomes: [RemoteBolusLedger.Key] = []
    @State private var confirmingUnreadable = false
    /// On a pump with no screen: the review of the unknown outcomes beside a fresh read of the pump.
    @State private var outcomeReview: UnknownOutcomeReview?
    /// Why a review couldn't be shown or cleared, for its alert.
    @State private var reviewProblem: String?

    /// - Parameter cancelMessage: what the cancel line says at first (the snapshot of a cancel waiting).
    init(model: AppModel, cancelMessage: String? = nil) {
        _model = Bindable(wrappedValue: model)
        _cancelMessage = State(initialValue: cancelMessage)
    }

    var body: some View {
        VStack(spacing: 10) {
            if model.pairing == nil {
                Card(icon: "antenna.radiowaves.left.and.right", tint: .secondary, title: "No pump connected") {
                    Text("Connect your pump to see glucose and give a bolus.").font(.subheadline).foregroundStyle(
                        .secondary)
                    Button("Connect a pump") { showPairing = true }.buttonStyle(.borderedProminent)
                }
            } else if let failure = model.linkFailure {
                Card(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Pump not connected") {
                    Text(PumpMessages.text(failure, wording: model.pumpWording)).font(.subheadline)
                }
            } else if model.connectionUnstable {
                Card(icon: "antenna.radiowaves.left.and.right.slash", tint: .orange, title: "Connection unstable") {
                    Text("The pump keeps dropping the link. Keep the phone close to the pump.").font(.subheadline)
                }
            }
            if model.watchHasPump, let text = PumpHolderCopy.explanation(model.pumpHolder) {
                Card(icon: "applewatch", tint: .secondary, title: PumpHolderCopy.title(model.pumpHolder)) {
                    Text(text).font(.subheadline)
                }
            }
            #if DEBUG
            // The Debug menu's API window, while it differs from Tandem's: a build that connects where Tandem's app
            // wouldn't says so on the screen the user looks at most.
            if let window = model.overriddenMobiAPIWindow {
                Card(icon: "hammer.fill", tint: .purple, title: "API window changed") {
                    Text(window).font(.subheadline)
                }
            }
            #endif
            if let recall = model.recallWarning {
                Card(icon: "exclamationmark.octagon.fill", tint: .red, title: recall.title) {
                    Text(recall.message).font(.subheadline)
                    Link("The FDA's recall notice", destination: recall.url).font(.subheadline)
                    Button("Continue with this pump") { model.acknowledgeRecall() }.buttonStyle(.bordered)
                }
            }
            if model.showsLowPowerAdvisory {
                Card(icon: "bolt.slash", tint: .orange, title: "Low Power Mode") {
                    Text(LowPowerAdvisory.message).font(.footnote)
                    Button("Dismiss") { model.dismissLowPowerAdvisory() }.buttonStyle(.bordered)
                }
            }
            ForEach(model.alertSnapshot?.banners ?? [], id: \.self) { banner in
                Card(icon: "exclamationmark.circle.fill", tint: .orange, title: banner.title) {
                    Text(banner.body(model.pumpWording)).font(.subheadline)
                    if banner.opensSettings {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    if banner == .unknownBolusOutcome,
                        model.display.capabilities.unknownOutcome == .pumpRecordsThenClearInApp
                    {
                        // A pump with no screen can't be checked: the outcome is cleared here, beside the
                        // pump's last bolus and IOB read just now.
                        Button(model.pumpWording.checkedThePump) {
                            Task {
                                if let review = await model.reviewUnknownOutcomes() {
                                    outcomeReview = review
                                } else if model.bolusBlock == .ledgerUnreadable {
                                    // Nothing on record to review while the record can't be read: that
                                    // banner's question is the one to answer.
                                    confirmingUnreadable = true
                                } else if await model.unresolvedOutcomes().isEmpty {
                                    await model.confirmUnknownOutcomesOnPump([])
                                } else {
                                    reviewProblem = Self.couldNotRead
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    } else if banner == .unknownBolusOutcome {
                        Button(model.pumpWording.checkedThePump) {
                            Task {
                                shownOutcomes = await model.unresolvedOutcomes().map(\.key)
                                if !shownOutcomes.isEmpty {
                                    confirmingOnPump = true
                                } else if model.bolusBlock == .ledgerUnreadable {
                                    // Nothing on record to confirm while the record can't be read: that
                                    // banner's question is the one to answer.
                                    confirmingUnreadable = true
                                } else {
                                    // Nothing unknown is on record any more: the banner catches up.
                                    await model.confirmUnknownOutcomesOnPump([])
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    if banner == .bolusRecordUnreadable {
                        Button(model.pumpWording.checkedThePump) { confirmingUnreadable = true }.buttonStyle(.bordered)
                    }
                }
            }
            if let status = model.latestOutcome, shows(status) {
                BolusBannerView(
                    banner: BolusBanner.make(
                        status.outcome, requestedUnits: status.requestedUnits, wording: model.pumpWording))
            }
            if model.cancellableBoluses.count > 1 {
                // Two boluses at once (one all now during an extended bolus's later part): each has its own
                // cancel, named for the bolus it stops, and goes to that bolus's ID only.
                ForEach(model.cancellableBoluses) { bolus in
                    cancelButton(
                        cancelInHand && cancellingBolusId == bolus.bolusId ? "Cancelling…" : bolus.cancelLabel,
                        bolusId: bolus.bolusId)
                }
            } else if bolusInProgress {
                // While the cancel waits for the pump's answer the button says so; pressing it sends again. With one
                // bolus on record that may still run, it goes to that bolus only, named when it is an extended one.
                let sole = model.cancellableBoluses.count == 1 ? model.cancellableBoluses.first : nil
                cancelButton(cancelInHand ? "Cancelling…" : Self.soleCancelTitle(sole), bolusId: sole?.bolusId)
            }
            if let cancelMessage { Text(cancelMessage).font(.footnote).foregroundStyle(.secondary) }
            PumpAlertsList(model: model)
        }
        .padding(.horizontal)
        .sheet(isPresented: $showPairing) { PairingSheet(model: model) { showPairing = false } }
        .sheet(item: $outcomeReview) { review in
            UnknownOutcomeReviewSheet(review: review, wording: model.pumpWording) {
                Task {
                    let cleared = await model.clearUnknownOutcomesInApp(review)
                    outcomeReview = nil
                    if !cleared {
                        reviewProblem = review.stillRunning ? UnknownOutcomeReviewSheet.stillRunning : Self.readTooOld
                    }
                }
            } onCancel: {
                outcomeReview = nil
            }
            .presentationDetents([.medium, .large])
        }
        .alert(
            reviewProblem ?? "",
            isPresented: Binding(get: { reviewProblem != nil }, set: { if !$0 { reviewProblem = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog(
            model.pumpWording.checkedThisBolusQuestion, isPresented: $confirmingOnPump,
            titleVisibility: .visible
        ) {
            Button(model.pumpWording.yesCheckedThePump) {
                let shown = shownOutcomes
                Task { await model.confirmUnknownOutcomesOnPump(shown) }
            }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text(
                "faBolus doesn't know how much of the last bolus went in. Confirming lets you bolus again; the "
                    + "outcome stays unknown until the pump's history settles it.")
        }
        .confirmationDialog(
            model.pumpWording.checkedEveryBolusQuestion, isPresented: $confirmingUnreadable,
            titleVisibility: .visible
        ) {
            Button(model.pumpWording.yesCheckedThePump) {
                Task {
                    switch await model.confirmUnreadableRecordOnPump() {
                    case .pumpNotRead?: reviewProblem = Self.couldNotRead
                    case .bolusRunning?: reviewProblem = Self.bolusStillRunning
                    case nil: break
                    }
                }
            }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text(model.pumpWording.unreadableRecordExplanation)
        }
    }

    static let couldNotRead =
        "faBolus couldn't read the pump's last bolus just now. Keep the phone near the pump and try again."
    static let readTooOld = "The pump's reading is no longer fresh. Review the last bolus again."
    static let bolusStillRunning =
        "The pump is still delivering a bolus. Bolusing can start again once it finishes; to stop it, cancel it."

    private var bolusInProgress: Bool { model.offersBolusCancel }

    /// The single cancel's title: an extended bolus by name, anything else as before.
    static func soleCancelTitle(_ sole: AppModel.CancellableBolus?) -> String {
        guard let sole, case .extended = sole.shape else { return "Cancel bolus" }
        return sole.cancelLabel
    }

    /// A cancel button: `bolusId` names the one bolus it stops, or `nil` for the bolus in progress. A tap that
    /// names none while an earlier tap's cancel is still in hand goes to the bolus that one named, so a second
    /// press never stops another bolus.
    private func cancelButton(_ title: String, bolusId: Int?) -> some View {
        Button(role: .destructive) {
            cancelTaps += 1
            let tap = cancelTaps
            let target = bolusId ?? (cancelInHand ? cancelTarget : nil)
            // Never a finished cancel's bolus: this tap's, until its attempt names the one it went to.
            cancelTarget = target
            cancellingBolusId = target
            cancelMessage = PumpMessages.cancelSent
            Task {
                let attempt = await model.cancelBolus(onlyIf: target)
                // A newer tap made while this one went to the pump goes to the bolus this one named.
                if let named = attempt.bolusId, cancelTarget == nil || cancelTarget == target { cancelTarget = named }
                if tap == cancelTaps { cancelMessage = PumpMessages.text(attempt.result, wording: model.pumpWording) }
            }
            Task {
                try? await Task.sleep(for: PumpMessages.cancelSlowAfter)
                if tap == cancelTaps, cancelMessage == PumpMessages.cancelSent {
                    cancelMessage = model.pumpWording.cancelSlow
                }
            }
        } label: {
            Label(title, systemImage: "stop.fill").font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(.red)
    }

    /// A cancel was tapped and the pump hasn't answered it yet.
    private var cancelInHand: Bool {
        cancelMessage == PumpMessages.cancelSent || cancelMessage == model.pumpWording.cancelSlow
    }

    /// An outcome stays up while it's in flight and for two minutes after it settles; an unknown one
    /// shows as the banner above instead.
    private func shows(_ status: AppModel.BolusStatus) -> Bool {
        if status.outcome.isUnknown { return false }
        return status.outcome.isInFlight || model.now.timeIntervalSince(status.at) < 120
    }
}

struct Card<Content: View>: View {
    let icon: String
    let tint: Color
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).font(.headline).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content
            }
            Spacer(minLength: 0)
        }
        .padding().frame(maxWidth: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }
}

struct BolusBannerView: View {
    let banner: BolusBanner

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            switch banner.kind {
            case .inProgress: ProgressView()
            case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(AppTheme.inRange)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title).font(.headline)
                if !banner.message.isEmpty { Text(banner.message).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding().frame(maxWidth: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// An unknown outcome beside the pump's own record, read just now, for a pump with no screen: what faBolus
/// sent, the pump's last bolus and its IOB. Clearing lets the user bolus again; the outcome stays unknown.
struct UnknownOutcomeReviewSheet: View {
    let review: UnknownOutcomeReview
    let wording: PumpWording
    let onClear: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if let explanation = wording.clearInAppExplanation {
                    Section { Text(explanation).font(.subheadline) }
                }
                Section("Sent by faBolus, outcome unknown") {
                    ForEach(review.outcomes, id: \.key) { entry in
                        LabeledContent(formatUnits(entry.request.totalUnits)) {
                            Text(Self.sentAt(entry), style: .time)
                        }
                    }
                }
                Section("The pump, read just now") {
                    if let last = review.pump.lastBolus {
                        LabeledContent("Last bolus") {
                            HStack(spacing: 0) {
                                Text(
                                    "\(formatUnits(last.deliveredUnits ?? 0)) of \(formatUnits(last.programmedUnits)), "
                                )
                                Text(last.startDate, style: .time)
                            }
                        }
                    } else {
                        LabeledContent("Last bolus", value: "None finished")
                    }
                    if let later = review.pump.lastExtendedBolus {
                        LabeledContent("Last extended part") {
                            HStack(spacing: 0) {
                                Text(
                                    "\(formatUnits(later.deliveredUnits ?? 0)) of \(formatUnits(later.programmedUnits)), "
                                )
                                Text(later.endDate, style: .time)
                            }
                        }
                    }
                    LabeledContent("Active insulin", value: formatUnits(review.pump.insulinOnBoardUnits))
                }
                Section {
                    // The pump still delivering one of them: a new bolus would stack on it, so there's nothing to
                    // clear until it ends, only to cancel.
                    if review.stillRunning {
                        Text(Self.stillRunning).font(.subheadline).foregroundStyle(.orange)
                    } else {
                        Button(wording.yesCheckedThePump, role: .destructive, action: onClear)
                    }
                }
            }
            .navigationTitle("Unknown bolus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not now", action: onCancel) }
            }
        }
    }

    static let stillRunning =
        "The pump is still delivering this bolus. It can be cleared once the pump finishes it; to stop it, cancel it."

    /// When the outcome became unknown, which is when faBolus last heard of the bolus.
    private static func sentAt(_ entry: RemoteBolusLedger.Entry) -> Date {
        if case .unknown(let since) = entry.outcome { return since }
        return entry.updatedAt
    }
}
