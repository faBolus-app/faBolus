import AppKit
import MacContent
import SwiftUI
import faBolusCore
import faBolusDesign

/// The menu bar item and the panel under it. The item is drawn again whenever what it shows changes, its values'
/// ageing included.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let model: MacModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    /// Uptime when the panel last began to close.
    private var closedAt = 0.0

    init(model: MacModel) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: PanelView(model: model))
        item.button?.target = self
        item.button?.action = #selector(toggle)
        draw()
    }

    private func draw() {
        let (content, colors) = withObservationTracking {
            (model.menuBar, model.settings.colorsGlucose)
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
        guard let button = item.button else { return }
        button.attributedTitle = Self.title(content, colors: colors)
        button.image = Self.mark(content)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel(content.spoken)
    }

    static func title(_ content: MenuBarContent, colors: Bool) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let out = NSMutableAttributedString()
        for (index, piece) in content.pieces.enumerated() {
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            switch piece.tone {
            case .plain: break
            case .range(let range): if colors { attributes[.foregroundColor] = NSColor(color(range)) }
            case .old: attributes[.foregroundColor] = NSColor.secondaryLabelColor
            case .alert: attributes[.foregroundColor] = NSColor.systemOrange
            }
            out.append(NSAttributedString(string: (index == 0 ? "" : " ") + piece.text, attributes: attributes))
        }
        return out
    }

    private static func color(_ range: GlucoseRange) -> Color {
        switch range {
        case .low: return AppTheme.low
        case .inRange: return AppTheme.inRange
        case .high: return AppTheme.high
        case .urgentHigh: return AppTheme.urgentHigh
        }
    }

    /// A crossed-out phone while the iPhone isn't there, else a drop while a bolus goes in.
    private static func mark(_ content: MenuBarContent) -> NSImage? {
        let name = content.phoneMissing ? "iphone.slash" : content.delivering ? "drop.fill" : nil
        return name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }

    /// The click that closes the panel, by being outside it, is also a click on this button when it lands here.
    @objc private func toggle() {
        if popover.isShown { return popover.performClose(nil) }
        guard ProcessInfo.processInfo.systemUptime - closedAt > 0.3 else { return }
        open(nil)
    }

    func open(_ tab: MacModel.Tab?) {
        guard let button = item.button else { return }
        if let tab { model.tab = tab }
        model.panelChanged(open: true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverWillClose(_ notification: Notification) { closedAt = ProcessInfo.processInfo.systemUptime }
    func popoverDidClose(_ notification: Notification) { model.panelChanged(open: false) }
}
