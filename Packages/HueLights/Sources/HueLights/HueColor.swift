import Foundation

/// A point in the CIE 1931 xy chromaticity space, the only color form CLIP v2 takes besides a white's
/// color temperature.
public struct CIEPoint: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// The chromaticity of an sRGB color (components 0…1, D65 white). The bridge maps a point outside a
    /// bulb's gamut to the nearest one it can show.
    public static func fromSRGB(red: Double, green: Double, blue: Double) -> CIEPoint {
        func linear(_ c: Double) -> Double {
            let v = min(max(c, 0), 1)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let r = linear(red), g = linear(green), b = linear(blue)
        let x = 0.4124 * r + 0.3576 * g + 0.1805 * b
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = 0.0193 * r + 0.1192 * g + 0.9505 * b
        let sum = x + y + z
        // Black has no chromaticity: the D65 white point stands in.
        guard sum > 0 else { return CIEPoint(x: 0.3127, y: 0.3290) }
        return CIEPoint(x: x / sum, y: y / sum)
    }
}

/// The colors a light can be set to. The glucose bands use the app's own band colors, so a bulb and the
/// dashboard agree.
public enum HueColor: String, Sendable, Hashable, Codable, CaseIterable {
    case deepRed, red, orange, yellow, green, cyan, blue, purple, magenta, white

    public var label: String {
        switch self {
        case .deepRed: "Deep red"
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .cyan: "Cyan"
        case .blue: "Blue"
        case .purple: "Purple"
        case .magenta: "Magenta"
        case .white: "White"
        }
    }

    /// sRGB components, 0…1. The first five are faBolusDesign's `AppTheme` band colors (`veryLow`, `low`,
    /// `urgentHigh`, `high`, `inRange`), repeated here because that package is SwiftUI-only.
    public var srgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .deepRed: (0.62, 0.08, 0.10)
        case .red: (0.90, 0.25, 0.22)
        case .orange: (0.95, 0.55, 0.15)
        case .yellow: (0.98, 0.76, 0.18)
        case .green: (0.30, 0.78, 0.36)
        case .cyan: (0.0, 0.85, 1.0)
        case .blue: (0.10, 0.30, 1.0)
        case .purple: (0.55, 0.20, 1.0)
        case .magenta: (1.0, 0.10, 0.85)
        case .white: (1.0, 0.92, 0.80)
        }
    }

    /// White is sent as a color temperature, which white-ambiance bulbs can show too; every other color as
    /// a chromaticity.
    public var whiteMirek: Int? { self == .white ? 300 : nil }

    public var xy: CIEPoint {
        let c = srgb
        return CIEPoint.fromSRGB(red: c.red, green: c.green, blue: c.blue)
    }
}
