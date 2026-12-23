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
        for (page, host) in zip(SettingsPage.allCases, Self.pages(model)) {
            let item = NSTabViewItem(viewController: host)
            item.label = page.rawValue
            item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
            tabs.addTabViewItem(item)
        }
        window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.setContentSize(SettingsView.size)
    }

    /// Every page is one size, known before it's shown, so the window doesn't grow or move with them. The window takes
    /// its title from the page.
    static func pages(_ model: MacModel) -> [NSViewController] {
        SettingsPage.allCases.map { page in
            let host = NSHostingController(rootView: SettingsView(model: model, page: page))
            host.sizingOptions = []
            host.preferredContentSize = SettingsView.size
            host.title = page.rawValue
            return host
        }
    }

    func show(_ page: SettingsPage) {
        if let index = SettingsPage.allCases.firstIndex(of: page) { tabs.selectedTabViewItemIndex = index }
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
