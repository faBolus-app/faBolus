import Alerts
import PhoneApp
import SwiftUI
import faBolusCore

/// Quiet now, on Settings › Alerts: turning it on asks how long, and on it says until when.
struct QuietNowRow: View {
    @Bindable var model: AppModel
    @Environment(\.timeZone) private var timeZone
    @State private var choosing = false

    var body: some View {
        Toggle(isOn: isOn) {
            Text("Quiet now")
            if let status { Text(status) }
        }
        .sheet(isPresented: $choosing) { QuietUntilSheet(model: model) { choosing = false } }
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { model.quietSetByHand },
            set: { on in if on { choosing = true } else { model.turnOffQuiet() } })
    }

    private var status: String? {
        guard model.quietSetByHand else { return model.isQuiet ? "On for a Focus" : nil }
        guard let end = model.settings.quietUntil else { return "Until you turn it off" }
        return "Until \(quietEndText(end, now: model.now, in: timeZone))"
    }
}

/// How long quiet mode lasts: the wake time first, a length, a time the user picks, or no end.
struct QuietUntilSheet: View {
    @Bindable var model: AppModel
    let onDone: () -> Void
    @Environment(\.timeZone) private var timeZone
    /// The time picked, before it is put on the day it next comes.
    @State private var picked: Date?

    var body: some View {
        let now = model.now
        let wake = model.quietWakeTime
        NavigationStack {
            Form {
                Section {
                    choice(
                        "Until \(text(wake.date))",
                        wake.fromSleepSchedule
                            ? "When your pump’s Sleep schedule ends" : "Your wake time in the bedtime check",
                        until: wake.date)
                    ForEach([1, 4], id: \.self) { hours in
                        let end = now.addingTimeInterval(TimeInterval(hours * 3600))
                        choice(hours == 1 ? "For 1 hour" : "For \(hours) hours", "Until \(text(end))", until: end)
                    }
                    choice("Until I turn it off", nil, until: nil)
                }
                Section {
                    DatePicker(
                        "Another time", selection: Binding(get: { picked ?? wake.date }, set: { picked = $0 }),
                        displayedComponents: .hourAndMinute)
                    let end = nextTime(picked ?? wake.date, after: now)
                    choice("Until \(text(end))", nil, until: end)
                }
            }
            .navigationTitle("Quiet for how long?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) } }
        }
        .presentationDetents([.medium, .large])
    }

    private func choice(_ title: String, _ note: String?, until end: Date?) -> some View {
        Button {
            model.turnOnQuiet(until: end)
            onDone()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func text(_ end: Date) -> String { quietEndText(end, now: model.now, in: timeZone) }

    /// The next time the clock shows the picked hour and minute.
    private func nextTime(_ picked: Date, after now: Date) -> Date {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.hour, .minute], from: picked)
        return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(86400)
    }
}

/// When quiet mode ends, with the day only when the time alone could be taken for today's.
func quietEndText(_ end: Date, now: Date, in timeZone: TimeZone) -> String {
    var calendar = Calendar.current
    calendar.timeZone = timeZone
    let time = end.formatted(.shortTime(in: timeZone))
    let tomorrow = !calendar.isDate(end, inSameDayAs: now) && end.timeIntervalSince(now) > 12 * 3600
    return tomorrow ? "\(time) tomorrow" : time
}

/// On Home, under the reading: that alerts are silent or off, which nothing else says while the user looks at it, with
/// the way back. And, once, whether the backup CGM's urgent low should sound while quiet.
struct AlertsReachHomeLines: View {
    @Bindable var model: AppModel
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.timeZone) private var timeZone

    private var policy: AlertPolicy? { model.alertSnapshot?.policy }
    private var alertsOff: Bool { policy?.allAlertsOff == true }

    var body: some View {
        if alertsOff {
            line(
                "bell.slash.fill",
                model.clearsPumpAlertsHere ? "faBolus’s own alerts are off" : "Alerts on this iPhone are off",
                model.clearsPumpAlertsHere ? "Your pump’s alerts still come" : "Only bolus results come"
            ) {
                Button("Turn on") { change { $0.allAlertsOff = false } }
            }
        }
        // With every alert off on a t:slim there is nothing left to be quiet.
        if let reason = model.quietReason, !alertsOff || model.clearsPumpAlertsHere {
            switch reason {
            case .byHand(let end):
                line(
                    "moon.fill", end.map { "Quiet until \(quietEndText($0, now: model.now, in: timeZone))" } ?? "Quiet",
                    "Most alerts arrive silently"
                ) {
                    Button("End") { model.turnOffQuiet() }.accessibilityLabel("End quiet")
                }
            case .focus:
                line("moon.fill", "Quiet during a Focus", "Most alerts arrive silently") {
                    if let navigation {
                        Button("Change") { navigation.open(.focus) }.accessibilityLabel("Change quiet during a Focus")
                    }
                }
            }
        }
        if policy?.asksAboutUrgentLow == true, model.chosenBackupSourceID != nil {
            Card(icon: "moon.fill", tint: .secondary, title: "Urgent lows while quiet") {
                Text(
                    "While faBolus is quiet, your backup CGM’s urgent low arrives silently. It comes only when the "
                        + "pump has no reading. Let it sound?"
                )
                .font(.subheadline)
                ViewThatFits(in: .horizontal) {
                    HStack { answers }
                    VStack(alignment: .leading) { answers }
                }
            }
        }
    }

    @ViewBuilder private var answers: some View {
        Button("Let it sound") { change { $0.answerUrgentLowWhileQuiet(true) } }.buttonStyle(.borderedProminent)
        Button("Keep it silent") { change { $0.answerUrgentLowWhileQuiet(false) } }.buttonStyle(.bordered)
    }

    private func change(_ edit: @escaping (inout AlertPolicy) -> Void) {
        Task {
            var policy = await model.alertPolicy()
            edit(&policy)
            await model.setAlertPolicy(policy)
        }
    }

    private func line(
        _ symbol: String, _ title: String, _ note: String, @ViewBuilder action: () -> some View
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium))
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            action().buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }
}
