import SwiftUI

@main
struct FaBolusWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchApp.self) private var app
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(flow: app.flow)
                .onChange(of: phase, initial: true) { app.looking(phase == .active) }
        }
    }
}
