import PhoneApp
import SwiftUI
import faBolusCore

/// The bedtime check: what starts it, the wake time, what it looks at, and how it tells you. It reads what
/// faBolus already has from the pump and never sends the pump anything.
struct BedtimeCheckSettingsView: View {
    @Bindable var model: AppModel
    @State private var policy = AlertPolicy()
    @State private var loaded = false
    /// Times are built, shown and picked in the view's own time zone (the device's in the app).
    @Environment(\.timeZone) private var timeZone

    private var settings: AppSettings { model.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Control-IQ Sleep starts", isOn: trigger(.controlIQSleep))
                Toggle("A Focus turns on", isOn: trigger(.focus))
                Toggle("At a set time", isOn: trigger(.time))
                if settings.bedtimeCheck.triggers.contains(.time) {
                    DatePicker("Time", selection: minutes(\.bedtimeMinutes), displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Start the check when")
            } footer: {
                Text(
                    "For a Focus, add faBolus’s filter to it in iOS Settings → Focus → Sleep (or another) → Add Filter, and turn on Bedtime check. You’re told at most once a night, however many of these happen."
                )
            }
            Section {
                Toggle("Follow the Sleep schedule", isOn: flag(\.wakeFollowsSleepSchedule))
                if let schedule = model.followedSleepSchedule {
                    LabeledContent("Wake time", value: clock(schedule.endMinutes))
                } else {
                    DatePicker("Wake time", selection: minutes(\.wakeMinutes), displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text(
                    "The check looks ahead to this time. Following the Sleep schedule takes the end of tonight’s Control-IQ Sleep schedule when the pump has one on, and this time otherwise."
                )
            }
            Section("Look at") {
                Toggle("Insulin", isOn: flag(\.checksInsulin))
                Toggle("Pump battery", isOn: flag(\.checksBattery))
                if settings.bedtimeCheck.checksBattery {
                    Stepper(
                        "Low-power alert at \(settings.bedtimeCheck.lowBatteryPercent)%", value: lowBattery,
                        in: BedtimeCheckSettings.lowBatteryRange, step: 5)
                }
                Toggle("CGM sensor", isOn: flag(\.checksCGM))
                Toggle("Auto-Off", isOn: flag(\.checksAutoOff))
            }
            Section {
                Toggle("Send a notification", isOn: notifies)
                Toggle("Also when all is clear", isOn: flag(\.sendsAllClear))
                    .disabled(!policy.isOn(.bedtimeCheck))
            } header: {
                Text("Tell me")
            } footer: {
                Text(
                    "The notification is time-sensitive and goes to the watch too. To have it come through Sleep, allow faBolus or time-sensitive notifications in that Focus. With it off the check still runs: the Hue lights can show it, and the Bedtime Check action in Shortcuts can pass it on, to text someone, say."
                )
            }
            Section {
                let report = model.bedtimeReport()
                if report.issues.isEmpty {
                    Text("Nothing looks likely to alert before morning.")
                } else {
                    ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                        Text(BedtimeWording(pump: model.pumpWording).line(issue))
                    }
                }
            } header: {
                Text("If it ran now")
            } footer: {
                Text(
                    "The overnight insulin is the higher of the pump’s rate now and what it delivered over the same hours last night, plus a quarter. The battery’s drain is the faster of what faBolus recorded over the same hours last night and over the last hours off the charger, plus a quarter; with too little recorded, 1.5% an hour."
                )
            }
        }
        .navigationTitle("Bedtime check")
        .task {
            policy = await model.alertPolicy()
            loaded = true
        }
    }

    private func trigger(_ trigger: BedtimeCheckSettings.Trigger) -> Binding<Bool> {
        Binding(
            get: { settings.bedtimeCheck.triggers.contains(trigger) },
            set: { on in
                if on {
                    settings.bedtimeCheck.triggers.insert(trigger)
                } else {
                    settings.bedtimeCheck.triggers.remove(trigger)
                }
            })
    }

    private var lowBattery: Binding<Int> {
        Binding(
            get: { settings.bedtimeCheck.lowBatteryPercent },
            set: { settings.bedtimeCheck.lowBatteryPercent = $0 })
    }

    private func flag(_ key: WritableKeyPath<BedtimeCheckSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings.bedtimeCheck[keyPath: key] }, set: { settings.bedtimeCheck[keyPath: key] = $0 })
    }

    private func minutes(_ key: WritableKeyPath<BedtimeCheckSettings, Int>) -> Binding<Date> {
        Binding(
            get: {
                time(settings.bedtimeCheck[keyPath: key])
            },
            set: { date in
                let c = calendar.dateComponents([.hour, .minute], from: date)
                settings.bedtimeCheck[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }

    private var notifies: Binding<Bool> {
        Binding(
            get: { policy.isOn(.bedtimeCheck) },
            set: {
                policy.setOn($0, for: .bedtimeCheck)
                guard loaded else { return }
                let policy = policy
                Task { await model.setAlertPolicy(policy) }
            })
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c
    }

    /// Today at a time of day, by the clock (not minutes from midnight, which a change to summer time shifts).
    private func time(_ minutes: Int) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: model.now) ?? model.now
    }

    private func clock(_ minutes: Int) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        return time(minutes).formatted(style)
    }
}
