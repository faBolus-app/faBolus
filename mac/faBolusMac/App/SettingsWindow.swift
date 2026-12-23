import AppKit
import SwiftUI

/// The settings window, its pages in the toolbar as in any Mac app. A page is built when it's shown and gone when it
/// isn't, so leaving the iPhone page ends a pairing half done.
@MainActor
final class SettingsWindow {
    private let window: NSWindow
    private let tabs = NSTabViewController()

    init(model: MacModel) {
        tabs.tabStyle = .toolbar
        for page in SettingsPage.allCases {
            let item = NSTabViewItem(
                viewController: NSHostingController(rootView: SettingsView(model: model, page: page)))
            item.label = page.rawValue
            item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
            tabs.addTabViewItem(item)
        }
        window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
    }

    func show(_ page: SettingsPage) {
        if let index = SettingsPage.allCases.firstIndex(of: page) { tabs.selectedTabViewItemIndex = index }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
