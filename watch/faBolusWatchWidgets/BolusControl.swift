import SwiftUI
import WidgetKit

/// For Control Center, the Smart Stack and an Ultra's Action button: opens the app at the bolus entry.
@available(watchOS 26.0, *)
struct BolusControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "FaBolusWatchBolus") {
            ControlWidgetButton(action: OpenBolusIntent()) { Label("Bolus", systemImage: "drop.fill") }
        }
        .displayName("Bolus")
        .description("Opens faBolus to enter a bolus. You confirm it there.")
    }
}
