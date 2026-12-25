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

    /// To the other panel's size and corners, when the user picks it.
    private func resize() {
        let size = withObservationTracking {
            PanelView.size(for: model)
        } onChange: { [weak self] in
            Task { @MainActor in self?.resize() }
        }
        panel.radius = model.settings.isSlim ? SlimView.radius : PanelWindow.radius
        guard panel.frame.size != size else { return }
        // The two aren't of one width: placed again under the item, and until it opens only given its size.
        if panel.isVisible { place() } else { panel.setContentSize(size) }
        panel.invalidateShadow()
    }

    private func draw() {
        let (content, colors) = withObservationTracking {
            (model.menuBar, model.settings.colorsGlucose)
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
        guard let button = item.button else { return }
        if content.bolusMarked {
            button.attributedTitle = NSAttributedString()
            button.image = Self.pill(content, colors: colors)
            button.imagePosition = .imageOnly
        } else {
            button.attributedTitle = Self.title(content, colors: colors)
            button.image = Self.mark(content)
            button.imagePosition = .imageLeading
        }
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

    /// The item while it marks a bolus: on a dark pill of its own, as the iPhone's Live Activity is, since a colored mark
    /// alone is lost on a menu bar that takes its color from the wallpaper. The edge shows it on a dark one.
    static func pill(_ content: MenuBarContent, colors: Bool) -> NSImage {
        let text = NSMutableAttributedString(attributedString: title(content, colors: colors))
        let all = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.foregroundColor, in: all) { color, range, _ in
            // What takes the menu bar's own color elsewhere has to be light here, whatever the menu bar is.
            if color == nil { text.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range) }
        }
        if let lead = content.lead {
            let dose = NSRange(location: 0, length: (lead.text as NSString).length)
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .bold)
            text.addAttribute(.font, value: font, range: dose)
        }
        let mark = mark(content)
        let markSize = mark?.size ?? .zero
        let textSize = text.size()
        let gap: CGFloat = mark == nil ? 0 : 4
        let side: CGFloat = 9
        let size = NSSize(
            width: (side + markSize.width + gap + textSize.width + side).rounded(.up),
            height: min(NSStatusBar.system.thickness, 22))
        // Drawn here and now, for each kind of screen: a drawing handler may be called on any thread.
        let image = NSImage(size: size)
        for scale in [1, 2] as [CGFloat] {
            guard
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            bitmap.size = size
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                let bounds = NSRect(origin: .zero, size: size)
                let shape = NSBezierPath(
                    roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2,
                    yRadius: bounds.height / 2)
                NSColor(white: 0.07, alpha: 1).setFill()
                shape.fill()
                NSColor(white: 1, alpha: 0.35).setStroke()
                shape.stroke()
                mark?.draw(
                    in: NSRect(
                        x: side, y: (bounds.height - markSize.height) / 2, width: markSize.width,
                        height: markSize.height))
                text.draw(at: NSPoint(x: side + markSize.width + gap, y: (bounds.height - textSize.height) / 2))
            }
            image.addRepresentation(bitmap)
        }
        image.isTemplate = false
        return image
    }

    private static let bolusColor = NSColor(AppTheme.insulin)

    /// The mark in front of the values. The crossed-out phone is the menu bar's own color; the others have theirs.
    static func mark(_ content: MenuBarContent) -> NSImage? {
        let system = { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        let (image, color): (NSImage?, NSColor?)
        switch content.mark {
        case .checkBolus: (image, color) = (system("exclamationmark.triangle.fill"), .systemOrange)
        case .phoneMissing: (image, color) = (system("iphone.slash"), nil)
        case .bolus: (image, color) = (StatusFigure.bolus.image, bolusColor)
        case .oldBolus: (image, color) = (StatusFigure.oldBolus.image, .secondaryLabelColor)
        case nil: return nil
        }
        // The first is the triangle's own sign, which would otherwise be lost in its color.
        let colors = color.map { content.mark == .checkBolus ? [.black, $0] : [$0] }
        return colors.map { image?.withSymbolConfiguration(.init(paletteColors: $0)) } ?? image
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
