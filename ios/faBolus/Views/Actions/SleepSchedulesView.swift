import PhoneApp
import SwiftUI
import faBolusCore

/// Control-IQ's sleep schedules: its two slots, each as the pump last reported it, opening a slot's details. Adding
/// one is turning an off slot on; removing one is turning it off.
struct SleepSchedulesView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                ForEach(SleepSchedules.slots, id: \.self) { slot in
                    NavigationLink {
                        SleepScheduleDetailView(model: model, slot: slot)
                    } label: {
                        LabeledContent(SleepScheduleCopy.slot(slot), value: summary(slot))
                    }
                    .disabled(!model.canOpenSleepSchedules)
                }
            } footer: {
                if model.pump.link == .connected, let closed = model.sleepSchedulesClosed {
                    Text(SleepScheduleCopy.closed(closed))
                } else {
                    Text(SleepScheduleCopy.footer)
                }
            }
            if model.offersControlIQActivities {
                Section {
                    PageRow("A Focus or Shortcut", .focus, value: onOff(model.settings.controlIQFollowsFocus))
                } header: {
                    Text("Sleep can also start with")
                } footer: {
                    Text(
                        "A Focus that ends during a schedule leaves Sleep on. A schedule may end a Sleep your Focus "
                            + "started.")
                }
            }
        }
        .navigationTitle("Sleep schedules")
        .task { await model.refreshSleepSchedules() }
    }

    private func summary(_ slot: Int) -> String {
        model.sleepScheduleSlots.map { SleepScheduleCopy.summary($0[slot]) } ?? PumpDisplay.unknown
    }
}

/// One slot: on or off, its start and end by the pump's clock, and its days. Save sends only what changed from
/// the pump's last report. Until the user changes something the screen follows the pump; after a save it shows
/// what the pump reports, never what was asked.
struct SleepScheduleDetailView: View {
    @Bindable var model: AppModel
    let slot: Int
    @State private var edit: ControlIQSleepSchedule?
    /// The times the user has picked since the screen last followed the pump.
    @State private var picked: SleepSchedules.Changes = []
    @State private var message: String?
    @State private var working = false

    var body: some View {
        Form {
            if let shown {
                Section {
                    Toggle(SleepScheduleCopy.on, isOn: enabledBinding)
                    if shown.enabled {
                        PumpClockPicker(
                            title: SleepScheduleCopy.start, minutes: binding(\.startMinutes, picks: .start))
                        PumpClockPicker(title: SleepScheduleCopy.end, minutes: binding(\.endMinutes, picks: .end))
                    }
                } footer: {
                    // Until both times are picked, that is what to say, not that the pump's midnights match.
                    if needsTimes {
                        Text(SleepScheduleCopy.pickTimes)
                    } else if let problem {
                        Text(SleepScheduleCopy.problem(problem))
                    }
                }
                if shown.enabled {
                    Section(SleepScheduleCopy.days) { DaysPicker(days: binding(\.days)) }
                }
                Section {
                    Button(SleepScheduleCopy.save) { save() }.disabled(!canSave)
                } footer: {
                    if !working, message == nil, model.canOpenSleepSchedules, let held = model.controlIQWriteHeld {
                        Text(held)
                    }
                }
            } else {
                Section { Text(SleepScheduleCopy.closed(.notRead)) }
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(SleepScheduleCopy.slot(slot))
        .asksBeforeLeaving(unsaved: !working && edit != nil && edit != read)
    }

    /// The slot as the pump last reported it.
    private var read: ControlIQSleepSchedule? {
        model.sleepScheduleSlots.flatMap { SleepSchedules.slots.contains(slot) ? $0[slot] : nil }
    }

    private var shown: ControlIQSleepSchedule? { edit ?? read }

    private var problem: SleepSchedules.Problem? {
        guard let edit, let read, !SleepSchedules.changes(from: read, to: edit).isEmpty else { return nil }
        return model.sleepScheduleProblem(slot: slot, edit)
    }

    private var canSave: Bool {
        guard let edit, let read else { return false }
        return !working && model.canSaveSleepSchedule && SleepSchedules.canSave(edit, read: read) && problem == nil
            && SleepSchedules.timesChosen(read: read, picked: picked)
    }

    /// On a slot the pump has never set, turned on, until the user has picked both times.
    private var needsTimes: Bool {
        guard let read, shown?.enabled == true else { return false }
        return !SleepSchedules.timesChosen(read: read, picked: picked)
    }

    private static let unset = ControlIQSleepSchedule(enabled: false, days: 0, startMinutes: 0, endMinutes: 0)

    private func binding<Value>(
        _ field: WritableKeyPath<ControlIQSleepSchedule, Value>, picks: SleepSchedules.Changes = []
    ) -> Binding<Value> {
        Binding(
            get: { (shown ?? Self.unset)[keyPath: field] },
            set: { value in
                guard var next = shown else { return }
                next[keyPath: field] = value
                edit = next
                picked.formUnion(picks)
                message = nil
            })
    }

    /// Turning a slot on keeps the pump's times; on a slot the pump has never set, Save waits for the user's own.
    /// Turning a never-set slot back off puts the pump's times back and forgets the picks, so an off slot saves no
    /// times the screen no longer shows.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { shown?.enabled ?? false },
            set: { on in
                guard var next = shown else { return }
                next.enabled = on
                if !on, let read, SleepSchedules.neverSet(read) {
                    next.startMinutes = read.startMinutes
                    next.endMinutes = read.endMinutes
                    picked = []
                }
                edit = next
                message = nil
            })
    }

    private func save() {
        guard let edit else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveSleepSchedule(slot: slot, edit)
            message = result.message
            // Sent (taken, or unanswered): the pump's report shows from here, never what was asked. Refused or
            // not sent: the edit stays to try again.
            if result.wasSent {
                self.edit = nil
                picked = []
            }
            working = false
        }
    }
}

/// A time of day by the pump's clock, which has no time zone, to the minute.
private struct PumpClockPicker: View {
    let title: String
    @Binding var minutes: Int
    private let utc = TimeZone(identifier: "UTC") ?? .gmt

    var body: some View {
        DatePicker(title, selection: date, displayedComponents: .hourAndMinute)
            .environment(\.timeZone, utc)
    }

    private var date: Binding<Date> {
        Binding(
            get: { Date(timeIntervalSince1970: TimeInterval(minutes * 60)) },
            set: { picked in
                let minute = Int((picked.timeIntervalSince1970 / 60).rounded(.down))
                minutes = ((minute % 1440) + 1440) % 1440
            })
    }
}

/// The days a schedule runs, Monday first as the pump numbers them (Monday bit 0 to Sunday bit 6).
private struct DaysPicker: View {
    @Binding var days: Int

    var body: some View {
        ForEach(0..<7, id: \.self) { bit in
            Toggle(name(bit), isOn: dayBinding(bit))
        }
    }

    private func name(_ bit: Int) -> String {
        // Calendar's names run Sunday first.
        let names = Calendar.autoupdatingCurrent.weekdaySymbols
        return names.count == 7 ? names[(bit + 1) % 7] : "\(bit + 1)"
    }

    private func dayBinding(_ bit: Int) -> Binding<Bool> {
        Binding(
            get: { days & (1 << bit) != 0 },
            set: { days = $0 ? days | (1 << bit) : days & ~(1 << bit) })
    }
}
