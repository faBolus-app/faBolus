import PhoneApp
import SwiftUI
import faBolusCore

/// Setting and ending a temporary basal: a percent and a duration, the profile's basal over that time, then Start;
/// while one runs, its percent and time left, and an end after a question. What shows is what the pump reports in
/// recent reads, read again after each write; one not known from a recent read is shown marked, with Start closed.
struct TempBasalView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var percent = TempBasal.defaultPercent
    @State private var minutes = TempBasal.defaultMinutes
    /// The percent is being typed: Start waits for the whole number.
    @State private var typing = false
    @State private var note: String?
    @State private var message: String?
    @State private var confirmingStop = false
    @State private var stoppedHere = false
    /// A temp rate was seen running since the screen opened or the last one ended, through any stretch where
    /// none was known.
    @State private var sawRunning = false
    /// The percent `applyPlan` just set, so its own change doesn't count as the user's.
    @State private var adjustedTo: Int?

    var body: some View {
        // Redrawn as time passes, not only when a reading changes: a temp rate read too long ago (during a link
        // loss, say) is shown marked as old, never as current.
        TimelineView(.periodic(from: .now, by: 20)) { _ in
            Form {
                switch model.tempRateState {
                case .running(let running):
                    runningSection(percent: "\(running.percent)%", showsTimeLeft: true, note: nil)
                case .runningRateNotRead(let last):
                    runningSection(
                        percent: TempBasalCopy.old(last?.percent), showsTimeLeft: false,
                        note: TempBasalCopy.rateNotRead)
                case .none:
                    setSection
                    stretchesSection
                case .unknown(let last): unknownSection(last)
                }
                if let message {
                    Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Temp rate")
            .alert(TempBasalCopy.stopQuestion, isPresented: $confirmingStop) {
                Button(TempBasalCopy.stop, role: .destructive) { stop() }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let running = model.runningTempRate {
                    Text(TempBasalCopy.stopDetail(percent: running.percent, timeLeft: timeLeft))
                } else if model.tempRateRuns {
                    Text(TempBasalCopy.stopDetailRateNotRead)
                }
            }
            // A temp rate that ends while the screen is open is said so, unless it was stopped here. Only a fresh
            // read showing none ends it: one that has merely become unknown (a link loss, a read the pump left
            // unanswered) may still be running.
            .onChange(of: model.tempRateState, initial: true) { _, state in
                switch state {
                case .running, .runningRateNotRead: sawRunning = true
                case .unknown: break
                case .none:
                    if sawRunning, !stoppedHere { message = TempBasalCopy.ended }
                    sawRunning = false
                    stoppedHere = false
                }
            }
            // An end that went unanswered, with a read after it showing the temp rate still on, didn't end it.
            .onChange(of: model.tempBasalWriteSettled) { _, settled in
                if settled, model.tempRateRuns { stoppedHere = false }
            }
            // A malfunction or the profile gone: the screen closes. Insulin stopping or a dropped link keeps it open,
            // with its buttons off, so what the last write said stays shown.
            .onChange(of: model.tempBasalScreenMustClose) { _, mustClose in
                if mustClose { dismiss() }
            }
        }
    }

    private var plan: TempBasalPlan { model.tempBasalPlan(percent: percent, minutes: minutes) }

    private var timeLeft: String? { model.pumpDisplay(now: model.now).tempRateTimeLeft }

    /// A temp rate the pump reports running, with End. One whose percent hasn't been read lately shows the last
    /// one marked as old, and no time left: both would come from that old read.
    private func runningSection(percent: String, showsTimeLeft: Bool, note: String?) -> some View {
        Section {
            LabeledContent(TempBasalCopy.percent, value: percent)
            if showsTimeLeft, let timeLeft { Text(timeLeft).foregroundStyle(.secondary) }
            Button(TempBasalCopy.stop, role: .destructive) { confirmingStop = true }
                .disabled(!model.canStopTempBasal)
        } footer: {
            if let why = model.tempBasalWriteClosed, model.pump.link == .connected {
                Text(why)
            } else if let note {
                Text(note)
            }
        }
    }

    /// No recent read says whether a temp rate runs: the last one known shows marked as old, and nothing can be
    /// started or ended until a read says.
    private func unknownSection(_ last: PumpTempRate?) -> some View {
        Section {
            LabeledContent(TempBasalCopy.percent, value: TempBasalCopy.old(last?.percent))
        } footer: {
            Text(TempBasalCopy.notKnown)
        }
    }

    private var setSection: some View {
        Section {
            NumberField(
                title: TempBasalCopy.percent, value: $percent, range: TempBasal.percentRange, suffix: "%",
                isEditing: $typing
            )
            .onChange(of: percent) { _, picked in applyPlan(picked) }
            DurationPicker(minutes: $minutes)
                .onChange(of: minutes) { _, _ in applyPlan(percent) }
            Button(TempBasalCopy.start) { start() }
                .disabled(typing || !plan.canStart || !model.canStartTempBasal)
        } footer: {
            if let note {
                Text(note)
            } else if !plan.canStart, let planNote = plan.note {
                Text(planNote)
            } else if percent == 100 {
                Text("Choose a rate other than 100%.")
            } else if let why = model.tempBasalWriteClosed, model.pump.link == .connected {
                Text(why)
            }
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
        message = nil
        Task { message = await model.startTempBasal(percent: percent, minutes: minutes).message }
    }

    private func stop() {
        stoppedHere = true
        Task {
            let result = await model.stopTempBasal()
            message = result.message
            // Unanswered may still have ended it; refused or never sent means it goes on.
            switch result.outcome {
            case .accepted, .unconfirmed: break
            case .refused, .notSent: stoppedHere = false
            }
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

/// Hours and minutes, 15 minutes to 72 hours.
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
