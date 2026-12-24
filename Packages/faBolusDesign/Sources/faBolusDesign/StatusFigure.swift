import SwiftUI
import faBolusCore

#if canImport(AppKit)
import AppKit
#endif

/// One mark for each thing the app reports, the same on every screen: a drop alone is always glucose, never insulin.
public enum StatusFigure: Hashable, Sendable {
    case glucose
    /// Insulin still working, wearing off over time.
    case activeInsulin
    case bolus
    /// A bolus that was going in when last heard of, and may have ended. An outline, so its color isn't all that says so.
    case oldBolus
    /// No insulin is being delivered, basal included. Not for Basal-IQ's pause, when a bolus still goes.
    case insulinStopped
    case basal
    /// The cartridge and how full it is, from 0 to 1, or `nil` where that isn't known or isn't the point.
    case cartridge(level: Double? = nil)
    case controlIQ(on: Bool)

    /// The levels drawn, in percent.
    static let cartridgeLevels = [0, 10, 25, 50, 75, 100]

    /// The drawn level nearest to `level`. Only an empty cartridge is drawn empty, and only a full one full.
    static func cartridgeLevel(_ level: Double) -> Int {
        let percent = level * 100
        if percent <= 0 { return 0 }
        if percent >= 100 { return 100 }
        return cartridgeLevels.dropFirst().dropLast().min { abs(Double($0) - percent) < abs(Double($1) - percent) }
            ?? 10
    }

    /// The system symbol or the asset that draws it.
    var name: String {
        switch self {
        case .glucose: return "drop.fill"
        case .activeInsulin: return "insulin.active"
        case .bolus: return "insulin.bolus"
        case .oldBolus: return "insulin.bolus.old"
        case .insulinStopped: return "insulin.stopped"
        case .basal: return "insulin.basal"
        case .cartridge(let level):
            guard let level, level.isFinite else { return "cartridge" }
            return "cartridge.\(Self.cartridgeLevel(level))"
        case .controlIQ(let on): return on ? "controliq.on" : "controliq.off"
        }
    }

    var isSystemSymbol: Bool { self == .glucose }

    /// The mark as a symbol. It takes the font's size and weight, the tint and Dynamic Type.
    public var symbol: Image {
        isSystemSymbol ? Image(systemName: name) : Image(name, bundle: .module, label: Text(label))
    }

    #if canImport(AppKit)
    /// The mark for AppKit, such as the menu bar.
    public var image: NSImage? {
        isSystemSymbol
            ? NSImage(systemSymbolName: name, accessibilityDescription: nil) : Bundle.module.image(forResource: name)
    }
    #endif

    /// What VoiceOver says for the mark where no text names it.
    public var label: String {
        switch self {
        case .glucose: return "Glucose"
        case .activeInsulin: return "Active insulin"
        case .bolus: return "Bolus"
        case .oldBolus: return "Bolus, may have ended"
        case .insulinStopped: return "Insulin stopped"
        case .basal: return "Basal"
        case .cartridge: return "Cartridge"
        case .controlIQ(let on): return on ? "Control-IQ on" : "Control-IQ off"
        }
    }
}

#Preview {
    let figures: [StatusFigure] =
        [
            .glucose, .activeInsulin, .bolus, .oldBolus, .insulinStopped, .basal, .controlIQ(on: true),
            .controlIQ(on: false)
        ]
        + [nil, 0, 0.1, 0.25, 0.5, 0.75, 1].map { .cartridge(level: $0) }
    return VStack(alignment: .leading, spacing: 10) {
        ForEach(figures, id: \.self) { figure in
            HStack(spacing: 16) {
                figure.symbol.font(.caption)
                figure.symbol.font(.title2.weight(.light))
                figure.symbol.font(.title2.weight(.black))
                figure.symbol.font(.title).symbolRenderingMode(.hierarchical)
                Text(figure.label)
            }
        }
    }
    .foregroundStyle(AppTheme.insulin)
    .padding()
}
