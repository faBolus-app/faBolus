import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The Bolus tab, there for every pump. Where the phone can't bolus it says why and opens the setting, rather than
/// leaving the tab bar; a bolus going from a watch or the Mac can still be cancelled from it.
struct BolusTabView: View {
    @Bindable var model: AppModel
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        NavigationStack {
            if model.showsBolusTab {
                BolusEntryView(model: model)
            } else {
                unavailable.navigationTitle("Bolus").navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private var unavailable: some View {
        VStack {
            if BolusCancelButtons.shows(model) { BolusCancelButtons(model: model).padding() }
            if model.settings.phoneReadOnly {
                ContentUnavailableView {
                    Label("View only is on", systemImage: "eye")
                } description: {
                    Text("This iPhone can’t bolus. Cancelling a bolus and clearing alerts still work.")
                } actions: {
                    Button("Open the setting") { navigation?.open(.whereToBolus) }
                        .buttonStyle(.bordered).controlSize(.large)
                }
            } else if model.awaitsPumpModel {
                ContentUnavailableView(
                    "Waiting for your pump", systemImage: "antenna.radiowaves.left.and.right",
                    description: Text("You can bolus once it connects. Keep your iPhone near it."))
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No bolus from this iPhone")
                    } icon: {
                        StatusFigure.bolus.symbol
                    }
                } description: {
                    Text("faBolus can’t bolus this pump.")
                }
            }
        }
    }
}
