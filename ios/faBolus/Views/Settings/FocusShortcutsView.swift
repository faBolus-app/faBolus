import AppIntents
import PhoneApp
import SwiftUI
import faBolusCore

/// Everything a Focus or a Shortcut may do, on one page. Each has to be on here and in the Focus itself, which iOS doesn't
/// let faBolus look at, so the page says so rather than which one is missing.
struct FocusShortcutsView: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        @Bindable var hue = model.hueLights
        Form {
            Section {
                Toggle("Quiet faBolus alerts", isOn: $settings.quietFollowsFocus)
                Toggle("Start the bedtime check", isOn: bedtime)
                Toggle("Switch Hue lights to night", isOn: $hue.settings.nightFollowsFocus)
                if model.offersControlIQActivities {
                    Toggle(isOn: $settings.controlIQFollowsFocus) {
                        Text("Start Exercise or Sleep")
                        Text("Shortcuts can too")
                    }
                    if settings.controlIQFollowsFocus {
                        LabeledContent("Your Focus asks for", value: focusAsks)
                    }
                }
                if model.offersPumpSounds {
                    Toggle(isOn: $settings.pumpSoundsFollowFocus) {
                        Text("Change the pump’s sounds")
                        Text("Shortcuts can too")
                    }
                    if let status = model.pumpSoundsFocusStatus {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("A Focus may")
            } footer: {
                Text("Also turn it on in the Focus itself, in iOS Settings.")
            }
            Section("These can start by time too") {
                if model.offersSleepSchedules {
                    PageRow("Sleep schedules on the pump", .sleepSchedules, value: model.sleepSchedulesSummary)
                }
                PageRow("Bedtime check", .bedtimeCheck, value: onOff(model.settings.bedtimeCheck.isOn))
            }
            Section {
                PageRow("Set up a Focus", .focusSetup)
                if model.offersControlIQActivities { PageRow("Start Exercise with a workout", .workouts) }
                PageRow("Ask Siri", .siri)
            } footer: {
                Text("Shortcuts can quiet faBolus too: add Turn On Quiet or Turn Off Quiet.")
            }
        }
        .navigationTitle("Focus & Shortcuts")
    }

    private var bedtime: Binding<Bool> {
        Binding(
            get: { model.settings.bedtimeCheck.triggers.contains(.focus) },
            set: { on in
                if on {
                    model.settings.bedtimeCheck.triggers.insert(.focus)
                } else {
                    model.settings.bedtimeCheck.triggers.remove(.focus)
                }
            })
    }

    /// Both switches on in one Focus is refused, and shown so.
    private var focusAsks: String {
        if model.controlIQFocusAsksBoth { return "Both, so neither" }
        return model.controlIQFocusAsksFor.map(ControlIQActivityCopy.name) ?? "Neither"
    }
}

/// The steps in iOS Settings, and what faBolus does and undoes.
struct FocusSetupView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            Section("In iOS Settings") {
                Label("Open Focus, then the one you want.", systemImage: "1.circle")
                Label("Tap Add Filter, then faBolus.", systemImage: "2.circle")
                Label("Turn on what this Focus should do.", systemImage: "3.circle")
            }
            Section("When the Focus ends") {
                Text("Alerts and Hue lights go back to normal.")
                if model.offersControlIQActivities {
                    Text("Exercise or Sleep stops only if faBolus started it for the Focus.")
                    Text("With both on in one Focus, faBolus starts neither.")
                }
                if model.offersPumpSounds {
                    Text("The pump’s sounds go back, unless you changed them since.")
                }
            }
            Section {
                Text(
                    "To get the bedtime check during Sleep, allow faBolus or time-sensitive notifications in that Focus."
                )
            }
        }
        .navigationTitle("Set up a Focus")
    }
}

/// How to run Exercise during an Apple Watch workout. iOS lets only the user make a personal automation, so faBolus
/// explains the steps and opens the Shortcuts app.
struct WorkoutsGuideView: View {
    var body: some View {
        Form {
            Section {
                Label("In Shortcuts, open Automation.", systemImage: "1.circle")
                Label("Add Apple Watch Workout.", systemImage: "2.circle")
                Label("Choose Starts, your workouts and Run Immediately.", systemImage: "3.circle")
                Label("Add Start Control-IQ Activity, then Exercise.", systemImage: "4.circle")
                Label("Do it again for Ends, with Stop Control-IQ Activity.", systemImage: "5.circle")
                if let url = URL(string: "shortcuts://") { Link("Open Shortcuts", destination: url) }
            } footer: {
                Text("Stopping Exercise at the end also stops one you started by hand.")
            }
            Section {
                PageRow("Let Shortcuts start Exercise or Sleep", .focus)
            } footer: {
                Text(
                    "Works whenever the Exercise or Sleep switch would. If it can’t, you get a notice and nothing is "
                        + "sent later. Whichever acts last, a Focus, a Shortcut, a sleep schedule or the switch, is what "
                        + "the pump runs.")
            }
        }
        .navigationTitle("Start Exercise with a workout")
    }
}

/// What Siri answers without any setup, and the actions in Shortcuts.
struct SiriGuideView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            Section {
                Text("“What’s my glucose in faBolus”")
                Text("“faBolus status”")
                Text("“When was my last bolus in faBolus”")
                Text("“How much insulin is left in faBolus”")
                Text("“faBolus alerts”")
            } header: {
                Text("Say")
            } footer: {
                Text("Siri never gives a bolus.")
            }
            Section("More actions in Shortcuts") {
                Text("Battery, basal, Control-IQ, CGM and the pump connection")
                Text("Turn quiet on or off")
                if model.offersControlIQActivities { Text("Start or stop Exercise or Sleep") }
                if model.offersPumpSounds { Text("Set the pump’s sounds") }
                ShortcutsLink()
            }
        }
        .navigationTitle("Ask Siri")
    }
}
