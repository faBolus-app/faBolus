import Alerts
import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// Home: the glucose, anything that needs the user, the chart, the status tiles, then the details, which fold. The bell
/// opens the full list of alerts.
struct HomeView: View {
    @Bindable var model: AppModel
    @Bindable var navigation: AppNavigation
    @Environment(\.scenePhase) private var scenePhase
    @State private var windowHours = 3
    @State private var chartHold = DashboardChartHold()
    @State private var showPairing = false
    private let windows = [3, 6, 12, 24]
    /// What the cancel line says at first (the snapshot of a cancel waiting).
    private let initialCancelMessage: String?

    init(model: AppModel, navigation: AppNavigation = AppNavigation(), cancelMessage: String? = nil) {
        _model = Bindable(wrappedValue: model)
        _navigation = Bindable(wrappedValue: navigation)
        initialCancelMessage = cancelMessage
    }

    /// The pump's open alerts, and faBolus's own that are showing: what the bell opens.
    private var openAlerts: Int {
        (model.display.alerts?.value.count ?? 0)
            + (model.alertSnapshot?.active ?? []).filter { $0.pumpAlert == nil }.count
    }

    var body: some View {
        NavigationStack(path: $navigation.home) {
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                let now = model.now
                let display = model.pumpDisplay(now: now)
                let plotted = chartHold.data(
                    DashboardChartData(
                        readings: model.glucoseHistory, iob: model.iobHistory, boluses: model.bolusMarkers,
                        deliveryChanges: model.deliveryChanges, now: now),
                    inBackground: scenePhase == .background)
                // A backup CGM shows glucose with no pump, so only no glucose at all leaves nothing to draw. A banner still
                // needs its place: a bolus left unsettled on a pump since unpaired is settled from Home.
                if !model.launched, model.pairing == nil {
                    // The saved pairing is still being read: nothing yet says there is no pump.
                    Color.clear
                } else if model.pairing == nil, model.chosenBackupSourceID == nil, plotted.readings.isEmpty,
                    (model.alertSnapshot?.banners ?? []).isEmpty, openAlerts == 0
                {
                    noPump
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            StatusRingView(
                                display: display, failoverSource: model.failoverSourceName,
                                bolusInProgress: bolusInProgress, openAlerts: openAlerts)
                            DashboardBanners(model: model, cancelMessage: initialCancelMessage)
                            // The chart right under the reading, so both fit on the first screen; then the tiles, the
                            // one summary.
                            chart(plotted).padding(.horizontal)
                            StatusPillsView(display: display, order: model.settings.pillsOrder).padding(.horizontal)
                            if !model.settings.detailsOrder.isEmpty { details(display) }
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
                    // With no bar, what scrolls up would run under the clock and the battery.
                    .safeAreaInset(edge: .top, spacing: 0) {
                        Color.clear.frame(height: 0).background(Color(.systemBackground), ignoresSafeAreaEdges: .top)
                    }
                }
            }
            // No bar over it: the tab says where this is, and the room goes to the chart. The title names the way back.
            .navigationTitle("Home")
            .toolbar(.hidden, for: .navigationBar)
            .opensAppPages(model)
        }
        .sheet(isPresented: $showPairing) { PairingSheet(model: model) { showPairing = false } }
        .dynamicTypeSize(...DynamicTypeSize.accessibility5)
    }

    private var noPump: some View {
        ContentUnavailableView {
            Label("No pump connected", systemImage: "antenna.radiowaves.left.and.right")
        } description: {
            Text("Connect your pump to see glucose and give a bolus.")
        } actions: {
            Button("Connect a pump") { showPairing = true }.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private func details(_ display: PumpDisplay) -> some View {
        @Bindable var settings = model.settings
        return DisclosureGroup(isExpanded: $settings.detailsOpen) {
            PumpDetailsCard(
                display: display, order: model.settings.detailsOrder,
                screenlessPump: model.showsPumpStateCard ? model : nil)
        } label: {
            Text("Details").font(.headline).foregroundStyle(Color.primary)
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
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
                showUnitLabel: settings.showGlucoseUnitLabels, alertLevels: model.chartAlertLevels,
                now: plotted.now
            )
            .equatable()
            // Its axis labels run into each other past this; VoiceOver reads the chart's values.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            HStack(spacing: 10) {
                Picker("Window", selection: $windowHours) {
                    ForEach(windows, id: \.self) { Text("\($0)h").tag($0) }
                }
                .pickerStyle(.segmented)
                Menu {
                    Toggle("Glucose", isOn: $settings.showGlucoseAxis)
                    Toggle("Active insulin", isOn: $settings.showIOBAxis)
                    Toggle("Boluses", isOn: $settings.showBolusBars)
                    Toggle("Basal", isOn: $settings.showBasal)
                } label: {
                    Image(systemName: "slider.horizontal.3").font(.body.weight(.medium)).frame(
                        minWidth: 32, minHeight: 32)
                }
                .menuActionDismissBehavior(.disabled)
                .accessibilityLabel("Chart lines")
            }
        }
        // The pump's CGM alert levels are read with their screens; the chart asks once when it is to draw them first.
        // Again once the pump connects: at launch Home appears before it, and the read then goes nowhere.
        .task(id: [settings.showPumpCGMAlertLimits, model.pump.link == .connected]) {
            await model.readChartAlertLevelsIfNeeded()
        }
    }
}

/// What needs the user, above Home's chart, most important first: no pump, why the link stopped, an unknown bolus outcome
/// to confirm on the pump, insulin stopped, notifications off, a bolus in progress or just finished, and the pump's own
/// alerts.
struct DashboardBanners: View {
    @Bindable var model: AppModel
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.timeZone) private var timeZone
    @State private var showPairing = false
    private let initialCancelMessage: String?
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
        initialCancelMessage = cancelMessage
    }

    var body: some View {
        VStack(spacing: 10) {
            if model.launched, model.pairing == nil {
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
            // The Debug menu's API window, while it differs from the usual one: a build that connects outside it says
            // so on the screen the user looks at most.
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
            let banners = model.alertSnapshot?.banners ?? []
            ForEach(banners.filter { $0 != .notificationsOff }, id: \.self) { bannerCard($0) }
            if model.insulinIsStopped { stoppedCard }
            if banners.contains(.notificationsOff) { bannerCard(.notificationsOff) }
            if let status = model.latestOutcome, shows(status) {
                BolusBannerView(
                    banner: BolusBanner.make(
                        status.outcome, requestedUnits: status.requestedUnits, wording: model.pumpWording))
            }
            BolusCancelButtons(model: model, cancelMessage: initialCancelMessage)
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
        .alert(
            model.pumpWording.checkedThisBolusQuestion, isPresented: $confirmingOnPump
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
        .alert(
            model.pumpWording.checkedEveryBolusQuestion, isPresented: $confirmingUnreadable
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

    private func bannerCard(_ banner: InAppBanner) -> some View {
        let problem = banner == .notificationsOff ? notificationProblem : nil
        return Card(icon: "exclamationmark.circle.fill", tint: .orange, title: problem?.title ?? banner.title) {
            Text(
                problem?.body(phoneIsDisplay: model.clearsPumpAlertsHere) ?? banner.body(model.pumpWording)
            )
            .font(.subheadline)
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

    private var notificationProblem: NotificationProblem? {
        model.alertSnapshot.flatMap { NotificationProblem($0.permission) }
    }

    /// No insulin at all is going in, which one tile among six said before. Where it is resumed depends on the pump.
    private var stoppedCard: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusFigure.insulinStopped.symbol.foregroundStyle(AppTheme.low).font(.headline).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(PumpTherapyCopy.insulinIsStopped).font(.headline)
                if let since = stoppedSince {
                    Text("Since \(since.formatted(.shortTime(in: timeZone))).").font(.subheadline)
                }
                if model.managesInsulin {
                    if let navigation {
                        Button("Open Pump") { navigation.tab = .pump }.buttonStyle(.bordered)
                    }
                } else {
                    Text("Resume it on the pump.").font(.subheadline)
                }
            }
            Spacer(minLength: 0)
        }
        .padding().frame(maxWidth: .infinity)
        .background(AppTheme.low.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }

    /// When it stopped, from the pump's history once that has come in; an older stop, since resumed, says nothing.
    private var stoppedSince: Date? {
        let changes = model.deliveryChanges.filter { $0.kind != .basalRate }
        guard let last = changes.max(by: { $0.date < $1.date }), last.kind == .suspended else { return nil }
        return Calendar.current.isDate(last.date, inSameDayAs: model.now) ? last.date : nil
    }

    static let couldNotRead =
        "faBolus couldn't read the pump's last bolus just now. Keep the phone near the pump and try again."
    static let readTooOld = "The pump's reading is no longer fresh. Review the last bolus again."
    static let bolusStillRunning =
        "The pump is still delivering a bolus. Bolusing can start again once it finishes; to stop it, cancel it."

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
    /// In a form its row is the card.
    var isRow = false

    var body: some View {
        if isRow {
            content
        } else {
            content.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var content: some View {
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
        .frame(maxWidth: .infinity)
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
