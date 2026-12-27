import AppIntents
import StatusContent
import SwiftUI
import WidgetKit

// The controls for Control Center, the Lock Screen and the Action button. On watchOS 26 and later an Apple Watch offers them
// too, and a tap there runs on the iPhone.

struct QuietControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        control(.quiet, "FaBolusQuiet", "Quiet", on: "moon.fill", off: "moon", tint: .indigo)
            .displayName("Quiet faBolus")
            .description("Makes faBolus's alerts silent until you wake. The pump still sounds.")
    }
}

struct ExerciseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        control(.exercise, "FaBolusExercise", "Exercise", on: "figure.run", off: "figure.run", tint: .green)
            .displayName("Control-IQ Exercise")
            .description("Starts and stops Exercise on a pump without its own screen.")
    }
}

struct SleepControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        control(.sleep, "FaBolusSleep", "Sleep", on: "bed.double.fill", off: "bed.double", tint: .purple)
            .displayName("Control-IQ Sleep")
            .description("Starts and stops Sleep on a pump without its own screen.")
    }
}

@MainActor private func control(
    _ control: StatusControl, _ kind: String, _ title: LocalizedStringKey, on: String, off: String, tint: Color
) -> some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: kind, provider: ControlState(control: control)) { shown in
        ControlWidgetToggle(title, isOn: shown.isOn, action: SetStatusControlIntent(control)) { isOn in
            // While a tap is on its way the switch already shows what was asked for.
            Label(isOn == shown.isOn ? shown.text : isOn ? "On" : "Off", systemImage: isOn ? on : off)
        }
        .tint(tint)
    }
}

/// What the app last saved, judged at the moment iOS draws it.
private struct ControlState: ControlValueProvider {
    let control: StatusControl
    var previewValue: ControlsState.Shown { .init(isOn: false, text: "Off") }
    func currentValue() async -> ControlsState.Shown { StatusSnapshotStore().loadControls().shown(control, at: .now) }
}
