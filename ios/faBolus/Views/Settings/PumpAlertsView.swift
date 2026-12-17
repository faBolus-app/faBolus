import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own alerts and reminders, for a pump with no screen of its own, following Tandem's Mobi app's Alerts
/// & Sounds screens: the low-insulin alert and Auto-Off, saved together, and a screen per reminder. What shows is
/// what the pump reports, read when the screen opens and again after each save. Each screen edits only what the
/// pump reported since it opened or since its last save (`readSince`), never a reading kept from before.
struct PumpAlertsView: View {
    @Bindable var model: AppModel
    @State private var readSince: Date?
    @State private var lowInsulin: Int?
    @State private var autoOffOn: Bool?
    @State private var autoOffHours: Int?
    /// Auto-Off is being turned to this, once the user says yes.
    @State private var askingAutoOff: Bool?
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, readSince: Date? = nil) {
        self.model = model
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            alarmsSection
            remindersSection
            // The pump's CGM alerts, apart from faBolus's own glucose alerts: their screen says which is which.
            Section {
                NavigationLink(PumpCGMAlertsCopy.title) { PumpCGMAlertsView(model: model) }
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpAlertsCopy.title)
        .task { await readFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readAgain(on: link, model) }
        .confirmationDialog(
            PumpAlertsCopy.autoOffQuestion(turningOn: askingAutoOff ?? true),
            isPresented: Binding(get: { askingAutoOff != nil }, set: { if !$0 { askingAutoOff = nil } }),
            titleVisibility: .visible
        ) {
            Button("Yes") { if let turningTo = askingAutoOff { autoOffOn = turningTo } }
            Button("No", role: .cancel) {}
        } message: {
            Text(PumpAlertsCopy.autoOffDetail(turningOn: askingAutoOff ?? true, hours: shownHours))
        }
    }

    private var settings: PumpUserSettings? { readSince.flatMap { model.pumpAlertSettings(readSince: $0) } }
    private var reminders: PumpReminders? { readSince.flatMap { model.pumpReminders(readSince: $0) } }


    // Before the read, Tandem's Mobi app's own defaults: 20 U and 12 hours.
    private var shownLow: Int {
        clamp(lowInsulin ?? settings?.lowInsulinThresholdUnits ?? 20, PumpAlertRules.lowInsulinRange)
    }
    private var shownOn: Bool { autoOffOn ?? settings?.autoOffEnabled ?? false }
    private var shownHours: Int {
        clamp(autoOffHours ?? settings?.autoOffHours ?? 12, PumpAlertRules.autoOffHoursRange)
    }

    /// Save is offered once the pump's settings are read and something differs from them.
    private var changed: Bool {
        guard let settings else { return false }
        return shownLow != settings.lowInsulinThresholdUnits || shownOn != settings.autoOffEnabled
            || shownHours != settings.autoOffHours
    }

    private var alarmsSection: some View {
        Section {
            Group {
                Stepper(
                    value: Binding(get: { shownLow }, set: { lowInsulin = $0 }), in: PumpAlertRules.lowInsulinRange
                ) {
                    LabeledContent(PumpAlertsCopy.lowInsulin, value: "\(shownLow) U")
                }
                // Either way, the user is asked first, as Tandem's Mobi app asks.
                Toggle(PumpAlertsCopy.autoOff, isOn: Binding(get: { shownOn }, set: { askingAutoOff = $0 }))
                if shownOn {
                    Picker(
                        PumpAlertsCopy.autoOffAfter,
                        selection: Binding(get: { shownHours }, set: { autoOffHours = $0 })
                    ) {
                        ForEach(Array(PumpAlertRules.autoOffHoursRange), id: \.self) { Text("\($0) h").tag($0) }
                    }
                }
            }
            // Nothing is edited until the pump's own values are in: a default shown as the pump's would be saved.
            .disabled(settings == nil)
            Button(PumpAlertsCopy.save) { saveAlarms() }
                .disabled(working || !changed || !model.canEditPumpAlerts)
        } header: {
            Text(PumpAlertsCopy.alertsHeader)
        } footer: {
            Text(settings == nil ? PumpAlertsCopy.notRead : PumpAlertsCopy.alertsFooter)
        }
    }

    private var remindersSection: some View {
        Section(PumpAlertsCopy.remindersHeader) {
            ForEach([PumpGlucoseReminderKind.low, .high, .afterBolus], id: \.self) { kind in
                NavigationLink {
                    GlucoseReminderView(model: model, kind: kind)
                } label: {
                    LabeledContent(PumpAlertsCopy.glucoseTitle(kind), value: glucoseSummary(kind))
                }
            }
            NavigationLink {
                MealRemindersView(model: model)
            } label: {
                LabeledContent(PumpAlertsCopy.mealTitle, value: mealSummary)
            }
            NavigationLink {
                SiteReminderView(model: model)
            } label: {
                LabeledContent(PumpAlertsCopy.siteTitle, value: siteSummary)
            }
        }
    }

    private func glucoseSummary(_ kind: PumpGlucoseReminderKind) -> String {
        guard let reminders else { return PumpAlertsCopy.notRead }
        let reminder = reminders.glucose(kind)
        return PumpAlertsCopy.glucoseSummary(
            enabled: reminder.enabled, minutes: reminder.frequency,
            threshold: reminders.thresholdMgdl(kind).map { glucoseText($0, model.settings.glucoseUnit) })
    }

    private var mealSummary: String {
        guard let reminders else { return PumpAlertsCopy.notRead }
        let on = reminders.mealBolus.filter(\.enabled).count
        return on == 0 ? PumpAlertsCopy.off : "\(on) \(PumpAlertsCopy.on.lowercased())"
    }

    private var siteSummary: String {
        guard let reminders else { return PumpAlertsCopy.notRead }
        return PumpAlertsCopy.siteSummary(
            enabled: reminders.siteChange.enabled, days: reminders.siteChangeDays,
            time: pumpClockText(reminders.siteChange.frequency))
    }

    private func saveAlarms() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.savePumpAlarms(
                lowInsulinUnits: shownLow, autoOffEnabled: shownOn, autoOffHours: shownHours, readSince: since)
            message = result.message
            // What shows next is the pump's own read after the save, whatever it answered.
            lowInsulin = nil
            autoOffOn = nil
            autoOffHours = nil
            await readAfterSave($readSince, model)
            working = false
        }
    }
}

/// One of the pump's glucose reminders: low, high, or after a bolus.
struct GlucoseReminderView: View {
    @Bindable var model: AppModel
    let kind: PumpGlucoseReminderKind
    @State private var readSince: Date?
    @State private var enabled: Bool?
    @State private var threshold: Int?
    @State private var minutes: Int?
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, kind: PumpGlucoseReminderKind, readSince: Date? = nil) {
        self.model = model
        self.kind = kind
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                Toggle(PumpAlertsCopy.glucoseTitle(kind), isOn: Binding(get: { shownEnabled }, set: { enabled = $0 }))
                if let range = kind.thresholdRange {
                    Picker(
                        PumpAlertsCopy.glucoseThresholdLabel(kind),
                        selection: Binding(get: { shownThreshold ?? range.lowerBound }, set: { threshold = $0 })
                    ) {
                        // Tandem's mg/dL values, each shown in the user's unit, so every choice is one its app
                        // could send.
                        ForEach(Array(range), id: \.self) { Text(glucoseText($0, model.settings.glucoseUnit)).tag($0) }
                    }
                }
                if kind == .low {
                    // Tandem's Mobi app lists the low reminder's 10 to 20 minutes, every minute.
                    Picker(
                        PumpAlertsCopy.glucoseMinutesLabel(kind),
                        selection: Binding(get: { shownMinutes }, set: { minutes = $0 })
                    ) {
                        ForEach(Array(kind.minutesRange), id: \.self) {
                            Text(formatDuration(TimeInterval($0 * 60))).tag($0)
                        }
                    }
                } else {
                    DurationWheels(
                        title: PumpAlertsCopy.glucoseMinutesLabel(kind), range: kind.minutesRange,
                        minutes: Binding(get: { shownMinutes }, set: { minutes = $0 }))
                }
                Button(PumpAlertsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                Text(reminders == nil ? PumpAlertsCopy.notRead : PumpAlertsCopy.glucoseFooter(kind))
            }
            .disabled(reminders == nil)
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpAlertsCopy.glucoseTitle(kind))
        .task { await readFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readAgain(on: link, model) }
    }

    private var reminders: PumpReminders? { readSince.flatMap { model.pumpReminders(readSince: $0) } }
    private var read: PumpReminders.Reminder? { reminders?.glucose(kind) }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownThreshold: Int? {
        guard let range = kind.thresholdRange else { return nil }
        return clamp(threshold ?? reminders?.thresholdMgdl(kind) ?? range.lowerBound, range)
    }
    private var shownMinutes: Int {
        let range = kind.minutesRange
        return clamp(minutes ?? read?.frequency ?? range.lowerBound, range)
    }

    private var changed: Bool {
        guard let reminders else { return false }
        return PumpGlucoseReminderChange(
            kind: kind, enabled: shownEnabled, thresholdMgdl: shownThreshold, minutes: shownMinutes,
            current: reminders) != nil
    }

    private func save() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveGlucoseReminder(
                kind, enabled: shownEnabled, thresholdMgdl: shownThreshold, minutes: shownMinutes, readSince: since)
            message = result.message
            enabled = nil
            threshold = nil
            minutes = nil
            await readAfterSave($readSince, model)
            working = false
        }
    }
}

/// The pump's four meal-bolus reminders: the pump's own, kept apart in name from faBolus's missed meal alert.
struct MealRemindersView: View {
    @Bindable var model: AppModel
    @State private var readSince: Date?

    init(model: AppModel, readSince: Date? = nil) {
        self.model = model
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                ForEach(0..<PumpAlertRules.mealReminderCount, id: \.self) { index in
                    NavigationLink {
                        MealReminderView(model: model, index: index)
                    } label: {
                        LabeledContent(PumpAlertsCopy.mealSlot(index), value: summary(index))
                    }
                }
            } footer: {
                Text(PumpAlertsCopy.mealFooter)
            }
        }
        .navigationTitle(PumpAlertsCopy.mealTitle)
        .task { await readFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readAgain(on: link, model) }
    }

    private func summary(_ index: Int) -> String {
        guard let since = readSince, let reminder = model.pumpReminders(readSince: since)?.mealBolus[safe: index]
        else { return PumpAlertsCopy.notRead }
        guard let window = reminder.mealWindow else {
            return reminder.enabled ? PumpAlertsCopy.mealOnTimeNotRead : PumpAlertsCopy.off
        }
        return PumpAlertsCopy.mealSummary(
            enabled: reminder.enabled, start: pumpClockText(window.startMinute),
            end: pumpClockText(window.startMinute + window.minutes), days: reminder.days)
    }
}

/// One meal-bolus reminder: a window of the day and the days it runs.
struct MealReminderView: View {
    @Bindable var model: AppModel
    let index: Int
    @State private var readSince: Date?
    @State private var enabled: Bool?
    @State private var start: Int?
    @State private var minutes: Int?
    @State private var days: Int?
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, index: Int, readSince: Date? = nil) {
        self.model = model
        self.index = index
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                Toggle(PumpAlertsCopy.mealSlot(index), isOn: Binding(get: { shownEnabled }, set: { enabled = $0 }))
                MinuteOfDayPicker(
                    title: PumpAlertsCopy.mealStart, minute: Binding(get: { shownStart }, set: { start = $0 }))
                DurationWheels(
                    title: PumpAlertsCopy.mealLength, range: PumpAlertRules.mealWindowMinutesRange,
                    minutes: Binding(get: { shownMinutes }, set: { minutes = $0 }))
                DayChips(days: Binding(get: { shownDays }, set: { days = $0 }))
                Button(PumpAlertsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                if reminders == nil {
                    Text(PumpAlertsCopy.notRead)
                } else if shownEnabled, shownDays == 0 {
                    Text(PumpAlertsCopy.mealNeedsDay)
                } else if let read, read.enabled, read.mealWindow == nil {
                    // The default window stands in for one the pump holds but faBolus can't read.
                    Text(PumpAlertsCopy.mealWindowNotRead)
                }
            }
            .disabled(reminders == nil)
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpAlertsCopy.mealSlot(index))
        .task { await readFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readAgain(on: link, model) }
    }

    private var reminders: PumpReminders? { readSince.flatMap { model.pumpReminders(readSince: $0) } }
    private var read: PumpReminders.Reminder? { reminders?.mealBolus[safe: index] }
    private var shownEnabled: Bool { enabled ?? read?.enabled ?? false }
    private var shownStart: Int { start ?? read?.mealWindow?.startMinute ?? PumpAlertRules.defaultMealStartMinute }
    private var shownMinutes: Int { minutes ?? read?.mealWindow?.minutes ?? PumpAlertRules.defaultMealWindowMinutes }
    private var shownDays: Int { days ?? read?.days ?? PumpAlertRules.everyDay }

    private var changed: Bool {
        guard let reminders else { return false }
        return PumpMealReminderChange(
            index: index, enabled: shownEnabled, startMinute: shownStart, minutes: shownMinutes, days: shownDays,
            current: reminders) != nil
    }

    private func save() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveMealReminder(
                index: index, enabled: shownEnabled, startMinute: shownStart, minutes: shownMinutes, days: shownDays,
                readSince: since)
            message = result.message
            enabled = nil
            start = nil
            minutes = nil
            days = nil
            await readAfterSave($readSince, model)
            working = false
        }
    }
}

/// The site change reminder: from the pump alerts screen, or at the end of a cartridge load.
struct SiteReminderView: View {
    @Bindable var model: AppModel
    @State private var readSince: Date?
    @State private var enabled: Bool?
    @State private var days: Int?
    @State private var minute: Int?
    @State private var message: String?
    @State private var working = false

    init(model: AppModel, readSince: Date? = nil) {
        self.model = model
        _readSince = State(initialValue: readSince)
    }

    var body: some View {
        Form {
            Section {
                Toggle(PumpAlertsCopy.siteTitle, isOn: Binding(get: { shownEnabled }, set: { enabled = $0 }))
                Picker(PumpAlertsCopy.siteDays, selection: Binding(get: { shownDays }, set: { days = $0 })) {
                    ForEach(Array(PumpAlertRules.siteChangeDaysRange), id: \.self) {
                        Text(PumpAlertsCopy.siteDaysValue($0)).tag($0)
                    }
                }
                MinuteOfDayPicker(
                    title: PumpAlertsCopy.siteTime, minute: Binding(get: { shownMinute }, set: { minute = $0 }))
                // Every field is sent each time, as Tandem's Mobi app sends them, so Save needs only the read.
                Button(PumpAlertsCopy.save) { save() }
                    .disabled(working || !model.canEditPumpAlerts)
            } footer: {
                Text(reminders == nil ? PumpAlertsCopy.notRead : PumpAlertsCopy.siteFooter)
            }
            .disabled(reminders == nil)
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpAlertsCopy.siteTitle)
        .task { await readFromNow($readSince, model) }
        .onChange(of: model.pump.link) { _, link in readAgain(on: link, model) }
    }

    private var reminders: PumpReminders? { readSince.flatMap { model.pumpReminders(readSince: $0) } }
    private var shownEnabled: Bool { enabled ?? reminders?.siteChange.enabled ?? false }
    /// A day count outside 1 to 3 shows as 3, as Tandem's Mobi app shows it.
    private var shownDays: Int {
        let range = PumpAlertRules.siteChangeDaysRange
        let held = reminders?.siteChangeDays ?? range.upperBound
        return days ?? (range.contains(held) ? held : range.upperBound)
    }
    private var shownMinute: Int { minute ?? model.siteReminderStartMinute }

    private func save() {
        guard let since = readSince else { return }
        working = true
        message = nil
        Task {
            let result = await model.saveSiteReminder(
                enabled: shownEnabled, days: shownDays, minuteOfDay: shownMinute, readSince: since)
            message = result.message
            enabled = nil
            days = nil
            minute = nil
            await readAfterSave($readSince, model)
            working = false
        }
    }
}

/// A time of day by the pump's clock, which has no time zone: picked and shown in UTC so no zone moves it.
private struct MinuteOfDayPicker: View {
    let title: String
    @Binding var minute: Int

    var body: some View {
        DatePicker(title, selection: date, displayedComponents: .hourAndMinute)
            .environment(\.timeZone, pumpClockZone)
    }

    private var date: Binding<Date> {
        Binding(
            get: { Date(timeIntervalSince1970: TimeInterval(minute * 60)) },
            set: { minute = ((Int($0.timeIntervalSince1970) / 60) % 1440 + 1440) % 1440 })
    }
}

/// A length of time in whole minutes, picked on an hour wheel and a minute wheel as Tandem's Mobi app picks it:
/// every minute in `range` can be chosen. The minute wheel starts at the range's first minute on its first hour and
/// stops at its last minute on its last hour.
private struct DurationWheels: View {
    let title: String
    let range: ClosedRange<Int>
    @Binding var minutes: Int

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: formatDuration(TimeInterval(minutes * 60)))
            HStack(spacing: 0) {
                Picker("Hours", selection: hour) {
                    ForEach(range.lowerBound / 60...range.upperBound / 60, id: \.self) { Text("\($0) h").tag($0) }
                }
                Picker("Minutes", selection: minute) {
                    ForEach(minuteChoices, id: \.self) { Text("\($0) min").tag($0) }
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 120)
        }
    }

    private var minuteChoices: [Int] {
        let hour = minutes / 60
        let first = hour == range.lowerBound / 60 ? range.lowerBound % 60 : 0
        let last = hour == range.upperBound / 60 ? range.upperBound % 60 : 59
        return Array(first...max(first, last))
    }

    // A change on either wheel that leaves the range is brought back into it, as Tandem's picker does.
    private var hour: Binding<Int> {
        Binding(get: { minutes / 60 }, set: { minutes = clamp($0 * 60 + minutes % 60, range) })
    }
    private var minute: Binding<Int> {
        Binding(get: { minutes % 60 }, set: { minutes = clamp(minutes / 60 * 60 + $0, range) })
    }
}

/// The days of the week, Monday first, each a button that turns its day on or off.
private struct DayChips: View {
    @Binding var days: Int

    var body: some View {
        HStack {
            Text(PumpAlertsCopy.mealDays)
            Spacer()
            ForEach(0..<7, id: \.self) { bit in
                let on = days & (1 << bit) != 0
                Button(PumpAlertsCopy.dayLetters[bit]) { days ^= 1 << bit }
                    .buttonStyle(.bordered)
                    .tint(on ? .accentColor : .secondary)
                    .accessibilityLabel(PumpAlertsCopy.daysText(1 << bit))
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// Starts a screen's read: only what the pump reports from now on counts, unless the screen was given an earlier
/// time to count from.
@MainActor
private func readFromNow(_ readSince: Binding<Date?>, _ model: AppModel) async {
    if readSince.wrappedValue == nil { readSince.wrappedValue = model.now }
    await model.refreshPumpAlerts()
}

/// After a save, only a read from then on counts, and one is asked for: the save's own read-back may already be
/// in, or nothing may have been sent to bring one.
@MainActor
private func readAfterSave(_ readSince: Binding<Date?>, _ model: AppModel) async {
    readSince.wrappedValue = model.now
    await model.refreshPumpAlerts()
}

/// Reads again once the pump reconnects, so a screen whose read was lost to a drop fills in.
@MainActor
private func readAgain(on link: PumpLinkState, _ model: AppModel) {
    guard link == .connected else { return }
    Task { await model.refreshPumpAlerts() }
}

private let pumpClockZone = TimeZone(identifier: "UTC") ?? .gmt

/// A minute of the day by the pump's clock, past midnight wrapping to the next day.
private func pumpClockText(_ minute: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval((minute % 1440) * 60)).formatted(
        Date.FormatStyle(date: .omitted, time: .shortened, timeZone: pumpClockZone))
}

private func glucoseText(_ mgdl: Int, _ unit: GlucoseUnit) -> String { "\(unit.format(mgdl: mgdl)) mg/dL" }

private func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
