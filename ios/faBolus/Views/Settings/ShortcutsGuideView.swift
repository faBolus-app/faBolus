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
                    "Each does what the Actions tab's switch does, once, and only when that switch could be used: the pump connected, Control-IQ on, a CGM session running, no malfunction, and this phone not read-only. Nothing is kept to send later; each run goes in the logbook, one that fails posts a notice, and they work on a locked iPhone."
                )
            }
            Section {
                step(1, "In the Shortcuts app, open Automation.")
                step(2, "Add a personal automation and choose Apple Watch Workout.")
                step(3, "Choose Starts, pick your workouts, and choose Run Immediately.")
                step(4, "Add Start Control-IQ Activity and choose Exercise.")
                step(5, "Repeat for Ends, with Stop Control-IQ Activity and Exercise.")
                if let url = URL(string: "shortcuts://") {
                    Link("Open Shortcuts", destination: url)
                }
            } header: {
                Text("Exercise during a workout")
            } footer: {
                Text(
                    "It runs on your iPhone, locked or not, when a workout starts or ends on your Apple Watch; nothing is needed on the watch. Stopping Exercise at the end also stops one you started by hand."
                )
            }
            Section {
                LabeledContent("Set Pump Sounds", value: "Each kind apart")
            } header: {
                Text("The pump's own sounds")
            } footer: {
                Text(
                    "Sets a loud, medium or low beep, or vibrate, for each kind of alert you choose, and leaves the rest. It works once Focus and Shortcuts is on in Alerts & sounds › Pump sounds & volume. The sounds stay until something changes them; a Focus with faBolus's filter can set them only while it lasts."
                )
            }
            Section {
                Text(
                    "A Focus can start and stop Exercise or Sleep too (see the Actions tab). Whichever acts last, a Focus, a Shortcut, a sleep schedule or the switch, is what the pump runs."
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
