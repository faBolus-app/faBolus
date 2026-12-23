import AppKit
import MacContent
import SwiftUI
import faBolusCore
import faBolusDesign

/// The menu bar item and the panel under it. The item is drawn again whenever what it shows changes, its values'
/// ageing included.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate {
    private let model: MacModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: PanelWindow
    /// A click in another app closes the panel, as it does a menu.
    private var clicksElsewhere: Any?
    /// Uptime when the panel last closed.
    private var closedAt = 0.0

    init(model: MacModel) {
        self.model = model
        panel = PanelWindow(PanelView(model: model), size: PanelView.size)
        super.init()
        panel.delegate = self
        item.button?.target = self
        item.button?.action = #selector(toggle)
        // On the press, as a menu: the same press closes an open panel, and its release must not open it again.
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        draw()
        resize()
    }

    /// The slim panel's size goes with what it shows. Its top stays where it is.
    private func resize() {
        let size = withObservationTracking {
            PanelView.size(for: model)
        } onChange: { [weak self] in
            Task { @MainActor in self?.resize() }
        }
        guard panel.frame.size != size else { return }
        let top = panel.frame.maxY
        panel.setFrame(
            NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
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
        button.toolTip = content.spoken
    }

    static func title(_ content: MenuBarContent, colors: Bool) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let out = NSMutableAttributedString()
        for (index, piece) in ([content.lead].compactMap { $0 } + content.pieces).enumerated() {
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            switch piece.tone {
            case .plain: break
            case .range(let range): if colors { attributes[.foregroundColor] = NSColor(color(range)) }
            case .old: attributes[.foregroundColor] = NSColor.secondaryLabelColor
            case .alert(.critical): attributes[.foregroundColor] = NSColor.systemRed
            case .alert(.warning), .attention: attributes[.foregroundColor] = NSColor.systemOrange
            case .alert(.info): break
            case .bolus: attributes[.foregroundColor] = bolusColor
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

    private static let bolusColor = NSColor(AppTheme.insulin)

    /// The mark in front of the values. The crossed-out phone is the menu bar's own color; the others have theirs.
    static func mark(_ content: MenuBarContent) -> NSImage? {
        let (name, color): (String, NSColor?)
        switch content.mark {
        case .checkBolus: (name, color) = ("exclamationmark.triangle.fill", .systemOrange)
        case .phoneMissing: (name, color) = ("iphone.slash", nil)
        case .bolus: (name, color) = ("drop.fill", bolusColor)
        case .oldBolus: (name, color) = ("drop", .secondaryLabelColor)
        case nil: return nil
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        return color.map { image?.withSymbolConfiguration(.init(paletteColors: [$0])) } ?? image
    }

    /// The click that closes the panel, by being outside it, is also a click on this button when it lands here.
    @objc private func toggle() {
        if panel.isVisible { return panel.close() }
        guard ProcessInfo.processInfo.systemUptime - closedAt > 0.3 else { return }
        model.turnToWhatMatters()
        open(nil)
    }

    func open(_ tab: MacModel.Tab?) {
        if let tab { model.tab = tab }
        model.panelChanged(open: true)
        if !panel.isVisible { place() }
        panel.makeKeyAndOrderFront(nil)
        guard clicksElsewhere == nil else { return }
        clicksElsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in MainActor.assumeIsolated { self?.closeFromOutside() }
        }
    }

    private func place() {
        guard let screen = item.button?.window?.screen ?? NSScreen.main else { return }
        let button = item.button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
        panel.setFrame(
            PanelWindow.frame(
                size: PanelView.size(for: model), item: button, screen: screen.frame, visible: screen.visibleFrame),
            display: true)
    }

    private func closeFromOutside() {
        #if DEBUG
        // Clicked through from another app, the demo has to stay.
        if DemoPhone.isOn { return }
        #endif
        panel.close()
    }

    func windowDidResignKey(_ notification: Notification) { closeFromOutside() }

    func windowWillClose(_ notification: Notification) {
        closedAt = ProcessInfo.processInfo.systemUptime
        if let clicksElsewhere { NSEvent.removeMonitor(clicksElsewhere) }
        clicksElsewhere = nil
        model.panelChanged(open: false)
    }
}
