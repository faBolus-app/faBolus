import AppKit
import SwiftUI

/// The panel's window. It is placed once, when it opens, and stays there: a popover follows the menu bar item it hangs
/// from, whose width changes with every reading. It takes the keyboard without bringing the app forward.
final class PanelWindow: NSPanel {
    static let radius: CGFloat = 14
    private static let gap: CGFloat = 6
    private static let margin: CGFloat = 8

    private let back = NSVisualEffectView()
    /// The corners', which are rounder on the slim panel.
    var radius = PanelWindow.radius { didSet { if radius != oldValue { back.maskImage = Self.mask(radius) } } }

    init<Content: View>(_ content: Content, size: CGSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow
        title = "faBolus"

        back.frame = NSRect(origin: .zero, size: size)
        back.material = .popover
        back.state = .active
        back.maskImage = Self.mask(radius)
        let host = NSHostingView(rootView: content)
        // The window has one size, so what is shown in it never moves or grows it.
        host.sizingOptions = []
        host.frame = back.bounds
        host.autoresizingMask = [.width, .height]
        back.addSubview(host)
        contentView = back
    }

    override var canBecomeKey: Bool { true }

    /// Escape.
    override func cancelOperation(_ sender: Any?) { close() }

    /// Under the item, whole and on its screen. An item macOS hasn't placed yet, or has no room for, says it is
    /// somewhere else than the menu bar: the panel then opens at the bar's right end.
    static func frame(size: CGSize, item: NSRect?, screen: NSRect, visible: NSRect) -> NSRect {
        let bar = NSRect(x: visible.minX, y: screen.maxY - 50, width: visible.width, height: 50)
        let middle = item.flatMap { bar.contains(NSPoint(x: $0.midX, y: $0.midY)) ? $0.midX : nil } ?? visible.maxX
        let x = min(max(middle - size.width / 2, visible.minX + margin), visible.maxX - size.width - margin)
        // From under the menu bar down; a screen too short for it cuts the bottom, never the top.
        return NSRect(
            x: x.rounded(), y: (visible.maxY - gap - size.height).rounded(), width: size.width, height: size.height)
    }

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
