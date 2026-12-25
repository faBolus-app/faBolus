// swift-tools-version: 6.0
// faBolusDesign — the shared, host-agnostic presentation layer: the glucose-band color tokens and
// accent/grey tokens. Depends on faBolusCore for the SINGLE classifier (GlucoseRange.classify) +
// thresholds (GlucoseThresholds) — logic stays in Core, presentation lives here. The app, the widgets
// and the Live Activity read band colors from this one place instead of re-implementing them.
//
// It also holds the pumps' symbols and pictures (`PumpFigure`), the CGM sensors' (`SensorFigure`)
// the marks for insulin, glucose and the cartridge (`StatusFigure`), and the loops that show a cartridge change
// (`CartridgeStepPicture`).
//
// This package deliberately provides no icon+word band-indicator view. The pinned VoiceOver zone
// word is composed inline as `.accessibilityLabel`/`.accessibilityValue` on each glucose surface
// (see `StatusRingView.a11yLabel`) rather than as a shared view type here.
import PackageDescription

let package = Package(
    name: "faBolusDesign",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v13)],
    products: [
        .library(name: "faBolusDesign", targets: ["faBolusDesign"])
    ],
    dependencies: [
        .package(path: "../faBolusCore")
    ],
    targets: [
        .target(
            name: "faBolusDesign", dependencies: ["faBolusCore"],
            // The app's own symbols and pictures. Xcode compiles the catalogs; `swift build` only copies them.
            resources: [.process("Resources")]),
        .testTarget(name: "faBolusDesignTests", dependencies: ["faBolusDesign"])
    ]
)
