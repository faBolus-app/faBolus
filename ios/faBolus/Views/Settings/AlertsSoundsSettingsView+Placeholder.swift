import PhoneApp
import SwiftUI

/// Stands in for the Alerts & sounds hub until it lands, so Settings' link compiles.
struct AlertsSoundsSettingsView: View {
    let model: AppModel
    var body: some View { NotificationSettingsView(model: model) }
}
