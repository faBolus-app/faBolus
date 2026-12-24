import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import faBolusDesign

/// The contrast of `AppTheme`'s own colors against the white of light mode and the black of dark mode, by WCAG
/// 2.1: 3:1 is the least for large text and graphics. On white only the low red reaches it, a known limit of the
/// band colors, which the band words beside them make up for.
struct AppThemeContrastTests {
    private static let largeTextMinimum = 3.0
    private static let bands = [AppTheme.inRange, AppTheme.high, AppTheme.urgentHigh, AppTheme.low]

    /// WCAG's relative luminance, 0 for black to 1 for white.
    private func luminance(_ color: Color) throws -> Double {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let srgb = try #require(color.cgColor?.converted(to: space, intent: .defaultIntent, options: nil))
        let linear = try #require(srgb.components).prefix(3).map { component in
            let c = Double(component)
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func onWhite(_ color: Color) throws -> Double { 1.05 / (try luminance(color) + 0.05) }
    private func onBlack(_ color: Color) throws -> Double { (try luminance(color) + 0.05) / 0.05 }

    /// The formula against WCAG's own figures: black on white is 21:1, and #767676 is just past 4.5:1.
    @Test func theFormulaGivesTheKnownRatios() throws {
        #expect(abs(try onWhite(Color(red: 0, green: 0, blue: 0)) - 21) < 0.001)
        #expect(abs(try onBlack(Color(red: 1, green: 1, blue: 1)) - 21) < 0.001)
        let gray = Double(0x76) / 255
        #expect(abs(try onWhite(Color(red: gray, green: gray, blue: gray)) - 4.54) < 0.02)
    }

    @Test func everyBandColorStandsOutInDarkMode() throws {
        for color in Self.bands {
            #expect(try onBlack(color) >= Self.largeTextMinimum, "\(color)")
        }
    }

    @Test func theLowRedStandsOutInLightMode() throws {
        #expect(try onWhite(AppTheme.low) >= Self.largeTextMinimum)
    }

    /// The basal teal reads as small text on both backgrounds about as well as the insulin indigo beside it.
    @Test func theBasalTealHasTheInsulinIndigosContrast() throws {
        let basal = try onWhite(AppTheme.basal)
        #expect(basal >= 4.3)
        #expect(try onBlack(AppTheme.basal) >= 4.5)
        #expect(abs(basal - (try onWhite(AppTheme.insulin))) < 0.3)
    }
}
