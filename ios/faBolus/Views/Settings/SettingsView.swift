import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// Settings: what the app does, in six rows, and a search over every setting. What changes the pump is on the Pump tab.
struct SettingsView: View {
    @Bindable var model: AppModel
    @Bindable var navigation: AppNavigation
    @State private var query = ""

    var body: some View {
        NavigationStack(path: $navigation.settings) {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    pages
                } else {
                    results
                }
            }
            .navigationTitle("Settings")
            .searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings"
            )
            .opensAppPages(model)
        }
    }

    @ViewBuilder private var pages: some View {
        Section {
            PageRow("Alerts", .alerts, symbol: "bell.and.waves.left.and.right")
            PageRow("Bolus", .bolus, icon: StatusFigure.bolus.symbol)
            PageRow("Display", .display, symbol: "chart.xyaxis.line")
        }
        Section {
            PageRow("Connected devices", .devices, symbol: "applewatch.radiowaves.left.and.right")
            PageRow("Focus & Shortcuts", .focus, symbol: "moon.fill")
        }
        Section { PageRow("Help & data", .help, symbol: "info.circle") }
    }

    @ViewBuilder private var results: some View {
        let found = SettingsSearch.results(query, model: model)
        let onThePump = SettingsSearch.onThePump(query, model: model)
        if found.isEmpty, onThePump.isEmpty {
            ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
        } else {
            ForEach(found) { PageRow($0.title, $0.page, note: $0.place) }
            if !onThePump.isEmpty {
                Section("Change this on your pump") { ForEach(onThePump) { Text($0.title) } }
            }
        }
    }
}
