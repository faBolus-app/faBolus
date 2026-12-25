import Testing
import UIKit

@testable import faBolusDesign

/// Every symbol and picture the design package can draw is in the built app. A missing one would draw as an empty space.
@MainActor
struct DesignAssetTests {
    nonisolated static let status: [StatusFigure] =
        [
            .activeInsulin, .bolus, .oldBolus, .insulinStopped, .basal, .controlIQ(on: true), .controlIQ(on: false),
            .cartridge()
        ]
        + StatusFigure.cartridgeLevels.map { .cartridge(level: Double($0) / 100) }

    @Test(
        arguments: PumpFigure.allCases.map(\.rawValue) + SensorFigure.allCases.map(\.rawValue) + status.map(\.name))
    func theSymbolLoads(_ name: String) throws {
        let symbol = try #require(UIImage(named: name, in: .faBolusDesign, with: nil))
        #expect(symbol.isSymbolImage)
    }

    @Test(arguments: PumpFigure.allCases) func thePictureHasALightAndADarkLook(_ figure: PumpFigure) throws {
        let picture = try #require(UIImage(named: figure.pictureName, in: .faBolusDesign, with: nil))
        let looks = [UIUserInterfaceStyle.light, .dark].map { style in
            picture.imageAsset?.image(with: UITraitCollection(userInterfaceStyle: style)).pngData()
        }
        #expect(looks[0] != nil && looks[0] != looks[1])
    }
}
