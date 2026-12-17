import PhoneApp
import SwiftUI
import faBolusCore

/// Setting and stopping a temp rate, following Tandem's Mobi app's Temp Rate screen: a percent and a duration,
/// the profile's basal over that time, then Start; while one runs, its percent and time left, and Stop after a
/// question. What shows is what the pump reports, read again after each write.
struct TempBasalView: View {
    @Bindable var model: AppModel
    @State private var percent = TempBasal.defaultPercent
    @State private var minutes = TempBasal.defaultMinutes
    @State private var note: String?
    @State private var message: String?
    @State private var working = false
    @State private var confirmingStop = false
    @State private var stoppedHere = false
    /// The percent `applyPlan` just set, so its own change doesn't count as the user's.
    @State private var adjustedTo: Int?

    var body: some View {
        Form {
            if let running = model.runningTempRate {
                runningSection(running)
            } else {
                setSection
                stretchesSection
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(TempBasalCopy.title)
        .confirmationDialog(TempBasalCopy.stopQuestion, isPresented: $confirmingStop, titleVisibility: .visible) {
            Button(TempBasalCopy.stop, role: .destructive) { stop() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let running = model.runningTempRate {
                Text(TempBasalCopy.stopDetail(percent: running.percent, timeLeft: timeLeft))
            }
        }
        // A temp rate that ends while the screen is open is said so, unless it was stopped here.
        .onChange(of: model.runningTempRate == nil) { wasNil, isNil in
            guard isNil, !wasNil else { return }
            if !stoppedHere { message = TempBasalCopy.ended }
            stoppedHere = false
        }
    }

    private var plan: TempBasalPlan { model.tempBasalPlan(percent: percent, minutes: minutes) }

    private var timeLeft: String? { model.pumpDisplay(now: model.now).tempRateTimeLeft }

    private func runningSection(_ running: PumpTempRate) -> some View {
        Section {
            LabeledContent(TempBasalCopy.percent, value: "\(running.percent)%")
            if let timeLeft { Text(timeLeft).foregroundStyle(.secondary) }
            Button(TempBasalCopy.stop, role: .destructive) { confirmingStop = true }
                .disabled(working || model.pump.link != .connected)
        }
    }

    private var setSection: some View {
        Section {
            Picker(TempBasalCopy.percent, selection: $percent) {
                ForEach(Array(TempBasal.percentRange), id: \.self) { Text("\($0)%").tag($0) }
            }
            .onChange(of: percent) { _, picked in applyPlan(picked) }
            DurationPicker(minutes: $minutes)
                .onChange(of: minutes) { _, _ in applyPlan(percent) }
            Button(TempBasalCopy.start) { start() }
                .disabled(working || !plan.canStart || model.pump.link != .connected)
        } footer: {
            if let note { Text(note) }
        }
    }

    private var stretchesSection: some View {
        Section(TempBasalCopy.affected) {
            ForEach(Array(plan.stretches.enumerated()), id: \.offset) { _, stretch in
                VStack(alignment: .leading, spacing: 2) {
                    Text(range(stretch)).font(.subheadline.weight(.semibold))
                    Text(rates(stretch)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Moves the picked percent to the one the plan keeps, and says why when it changed it. The percent this sets
    /// fires `onChange` again, which must leave the note alone.
    private func applyPlan(_ picked: Int) {
        guard picked != adjustedTo else {
            adjustedTo = nil
            return
        }
        let kept = model.tempBasalPlan(percent: picked, minutes: minutes)
        note = kept.note
        if kept.percent != picked {
            adjustedTo = kept.percent
            percent = kept.percent
        }
    }

    private func start() {
        working = true
        message = nil
        Task {
            let result = await model.startTempBasal(percent: percent, minutes: minutes)
            message = result.message
            working = false
        }
    }

    private func stop() {
        working = true
        stoppedHere = true
        Task {
            let result = await model.stopTempBasal()
            message = result.message
            // Unconfirmed may still have stopped it: only a refusal means the temp rate goes on.
            if !result.succeeded && result.message != TempBasalCopy.unconfirmed { stoppedHere = false }
            working = false
        }
    }

    private func range(_ stretch: TempBasal.AffectedSegment) -> String {
        let day =
            switch stretch.day {
            case 0: "Today"
            case 1: "Tomorrow"
            default: "Day \(stretch.day + 1)"
            }
        return "\(day), \(clock(stretch.startMinute))–\(clock(stretch.endMinute))"
    }

    private func rates(_ stretch: TempBasal.AffectedSegment) -> String {
        guard let basal = stretch.basalUnitsPerHour, let adjusted = stretch.adjustedUnitsPerHour else {
            return "Basal not set"
        }
        return "\(formatUnits(basal))/hr → \(formatUnits(adjusted))/hr"
    }

    /// A time by the pump's clock, which has no time zone.
    private func clock(_ minute: Int) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        return Date(timeIntervalSince1970: TimeInterval((minute % 1440) * 60)).formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, timeZone: utc))
    }
}

/// Hours and minutes, 15 minutes to 72 hours, as Tandem's Mobi app's duration wheels offer.
private struct DurationPicker: View {
    @Binding var minutes: Int

    var body: some View {
        HStack {
            Text(TempBasalCopy.duration)
            Spacer()
            Picker("Hours", selection: hours) {
                ForEach(0...72, id: \.self) { Text("\($0) h").tag($0) }
            }
            .labelsHidden()
            Picker("Minutes", selection: mins) {
                ForEach(0..<60, id: \.self) { Text("\($0) min").tag($0) }
            }
            .labelsHidden()
        }
    }

    private var hours: Binding<Int> {
        Binding(get: { minutes / 60 }, set: { minutes = clamp($0 * 60 + minutes % 60) })
    }

    private var mins: Binding<Int> {
        Binding(get: { minutes % 60 }, set: { minutes = clamp((minutes / 60) * 60 + $0) })
    }

    private func clamp(_ value: Int) -> Int {
        min(max(value, TempBasal.minutesRange.lowerBound), TempBasal.minutesRange.upperBound)
    }
}
