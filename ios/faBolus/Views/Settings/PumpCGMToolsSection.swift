import PhoneApp
import SwiftUI
import faBolusCore

/// Calibrating the pump's CGM, its details and its history, on a pump whose Dexcom sensor is managed from the phone,
/// as Tandem's Mobi app offers them from its CGM screen. A t:slim never shows it.
struct PumpCGMToolsSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            NavigationLink(CGMCalibrationCopy.title) { CGMCalibrateView(model: model) }
                .disabled(!model.canCalibrateCGM)
            NavigationLink(CGMInfoCopy.title) { CGMInfoView(model: model) }
            NavigationLink(CGMHistoryCopy.title) { CGMHistoryView(model: model) }
        } footer: {
            if !model.canCalibrateCGM { Text(CGMCalibrationCopy.notOffered) }
        }
        .listSectionSpacing(.compact)
    }
}

/// Calibrate CGM: a fingerstick, confirmed, then sent to the pump. After a calibration the pump took, a low BG gets
/// a notice, and a correction may be offered for 3 minutes, whose Yes opens the bolus screen with the BG filled in.
struct CGMCalibrateView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var confirming = false
    @State private var sending = false
    @State private var result: CGMCalibrationResult?
    /// The fingerstick last sent, for the low notice's words.
    @State private var sentMgdl: Int?
    @State private var lowNotice = false
    @State private var offer: CalibrationCorrectionOffer?
    @State private var note: String?
    @FocusState private var focused: Bool

    private var unit: GlucoseUnit { model.settings.glucoseUnit }
    private var mgdl: Int? { unit.parse(text.trimmingCharacters(in: .whitespaces)) }
    private var valid: Bool { mgdl.map(CGMCalibration.isValid) ?? false }

    var body: some View {
        Form {
            Section {
                LabeledContent(CGMCalibrationCopy.entry) {
                    HStack(spacing: 4) {
                        TextField("", text: $text).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .focused($focused)
                        Text(ProfilesCopy.unitName(unit)).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(CGMCalibrationCopy.footer)
                    if !text.isEmpty, !valid {
                        Text(CGMCalibrationCopy.invalid(unit: unit)).foregroundStyle(.orange)
                    }
                    if sending { Text(CGMCalibrationCopy.sending) }
                }
            }
            if let message = result?.message ?? note {
                Section {
                    Text(message).font(.footnote)
                        .foregroundStyle(result?.succeeded == false ? Color.orange : Color.secondary)
                }
            }
        }
        .navigationTitle(CGMCalibrationCopy.title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(CGMCalibrationCopy.send) {
                    focused = false
                    confirming = true
                }
                .disabled(sending || !valid || !model.canCalibrateCGM)
            }
        }
        .confirmationDialog(
            mgdl.map { CGMCalibrationCopy.confirmTitle($0, unit: unit) } ?? CGMCalibrationCopy.title,
            isPresented: $confirming, titleVisibility: .visible
        ) {
            Button(CGMCalibrationCopy.send) { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(CGMCalibrationCopy.confirmMessage)
        }
        .alert(CGMCalibrationCopy.lowTitle, isPresented: $lowNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sentMgdl.map { CGMCalibrationCopy.lowMessage($0, unit: unit) } ?? "")
        }
        .alert(
            CGMCalibrationCopy.offerTitle,
            isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } }), presenting: offer
        ) { shown in
            Button(CGMCalibrationCopy.offerYes) {
                if model.openBolusForCalibration(shown) {
                    dismiss()
                } else {
                    note = CGMCalibrationCopy.offerExpired
                }
            }
            Button(CGMCalibrationCopy.offerNo, role: .cancel) {}
        } message: { shown in
            Text(CGMCalibrationCopy.offerMessage(shown, unit: unit))
        }
        // The offer closes by itself after 3 minutes, as Tandem's Mobi app closes it.
        .task(id: offer) {
            guard let open = offer else { return }
            let wait = open.expiresAt.timeIntervalSince(model.now)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, offer == open else { return }
            offer = nil
            note = CGMCalibrationCopy.offerExpired
        }
    }

    private func send() {
        guard let mgdl else { return }
        sending = true
        note = nil
        result = nil
        sentMgdl = mgdl
        Task {
            let outcome = await model.calibrateCGM(mgdl: mgdl)
            sending = false
            result = outcome
            switch outcome.followUp {
            case .lowNotice?: lowNotice = true
            case .correctionOffer(let open)?: offer = open
            case nil: break
            }
        }
    }
}

/// The pump's CGM details, as it last reported them.
struct CGMInfoView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                if model.cgmInfoRows.isEmpty {
                    Text(CGMInfoCopy.none).foregroundStyle(.secondary)
                } else {
                    ForEach(model.cgmInfoRows) { LabeledContent($0.label, value: $0.value) }
                }
            } footer: {
                Text(CGMInfoCopy.footer)
            }
        }
        .navigationTitle(CGMInfoCopy.title)
    }
}

/// The pump's CGM alerts, sensor sessions and calibrations from its history, newest first, by day.
struct CGMHistoryView: View {
    @Bindable var model: AppModel
    @State private var filter: HistoryEvent.Category?
    /// Days and times in the phone's time zone, or one set for the view (the snapshot tests').
    @Environment(\.timeZone) private var timeZone

    private var filtered: [HistoryEvent] {
        filter.map { f in model.cgmHistory.filter { $0.category == f } } ?? model.cgmHistory
    }

    private var sections: [(day: Date, events: [HistoryEvent])] {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in
            (day, (groups[day] ?? []).sorted(by: HistoryEvent.newestFirst))
        }
    }

    var body: some View {
        Group {
            if model.cgmHistory.isEmpty {
                ContentUnavailableView(
                    CGMHistoryCopy.empty, systemImage: "sensor.tag.radiowaves.forward",
                    description: Text(CGMHistoryCopy.emptyDetail))
            } else {
                List {
                    ForEach(sections, id: \.day) { section in
                        Section(
                            section.day.formatted(
                                Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: timeZone))
                        ) {
                            ForEach(section.events) { LogbookRow(event: $0) }
                        }
                    }
                }
            }
        }
        .navigationTitle(CGMHistoryCopy.title)
        .refreshable { await model.syncHistory() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(CGMHistoryCopy.all) { filter = nil }
                    Divider()
                    ForEach(HistoryEvent.Category.cgmCases, id: \.self) { category in
                        Button {
                            filter = category
                        } label: {
                            Label(CGMHistoryCopy.categoryName(category), systemImage: category.symbol)
                        }
                    }
                } label: {
                    Image(
                        systemName: filter == nil
                            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter CGM events")
                .accessibilityValue(filter.map(CGMHistoryCopy.categoryName) ?? CGMHistoryCopy.all)
            }
        }
    }
}
