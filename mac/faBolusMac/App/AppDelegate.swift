import AppKit
import MacContent
import RemoteClient

/// The menu bar app: no window of its own and no Dock icon. It builds the link to the iPhone at launch and keeps it
/// for as long as it runs.
@main @MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: MacModel?
    private var statusItem: StatusItemController?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        #if DEBUG
        // In the Dock, so tools that work with apps can find the demo.
        if DemoPhone.isOn { app.setActivationPolicy(.regular) }
        #endif
        // Kept for the app's life: `NSApplication` doesn't hold its delegate.
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = MacModel.launched()
        self.model = model
        let item = StatusItemController(model: model)
        statusItem = item
        model.openPanel = { [weak item] tab in item?.open(tab) }
        model.start()
        if !model.isPaired { model.showSettings(.iPhone) }
        #if DEBUG
        if DemoPhone.isOn {
            item.open(nil)
            if CommandLine.arguments.contains("--settings") { model.showSettings() }
        }
        #endif
    }

    /// Opened again from the Finder: there's no window to bring forward, so the panel opens.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        statusItem?.open(nil)
        return false
    }
}
