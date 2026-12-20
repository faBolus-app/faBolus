import SwiftUI

/// How to run Exercise and Sleep from Shortcuts, and Exercise during an Apple Watch workout, for a pump whose
/// activities are switched from the phone. iOS lets only the user make a personal automation, so faBolus explains
/// the steps and opens the Shortcuts app; it can't make the automation itself.
struct ShortcutsGuideView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Start Control-IQ Activity", value: "Exercise or Sleep")
                LabeledContent("Stop Control-IQ Activity", value: "Exercise or Sleep")
            } header: {
                Text("faBolus's actions")
            } footer: {
                Text(
                    "Each does what the switch in the Actions tab does, once, and only when that switch could be used: the pump connected, Control-IQ on, a CGM session running, no malfunction, and this phone not read-only. Nothing is kept to send later. Each run says what the pump reports and goes in the logbook; one that fails posts a notice too. They run on a locked iPhone too."
                )
            }
            Section {
                step(1, "Open the Shortcuts app and go to Automation.")
                step(2, "Add a new personal automation and choose Apple Watch Workout.")
                step(3, "Choose Starts, pick the workouts you want, and choose Run Immediately.")
                step(4, "Add faBolus's Start Control-IQ Activity action and choose Exercise.")
                step(5, "Make a second automation the same way for Ends, with Stop Control-IQ Activity and Exercise.")
                if let url = URL(string: "shortcuts://") {
                    Link("Open Shortcuts", destination: url)
                }
            } header: {
                Text("Exercise during a workout")
            } footer: {
                Text(
                    "The automation runs on your iPhone when a workout starts or ends on your Apple Watch; faBolus needs nothing on the watch. It runs with your iPhone locked. Stopping Exercise at the end also stops one you started by hand during the workout."
                )
            }
            Section {
                Text(
                    "A Focus can start and stop Exercise or Sleep too: see the Actions tab. Whichever acts last, a Focus, a Shortcut, a sleep schedule or the switch, is what the pump runs, and each says what it did."
                )
            }
        }
        .navigationTitle("Shortcuts & workouts")
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "\(number).circle")
        }
    }
}
