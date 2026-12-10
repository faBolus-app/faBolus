// swift-tools-version: 6.0
// GlucoseEffects: Loop's glucose-effect math, ported from LoopKit/LoopAlgorithm (MIT): units, insulin
// on board and insulin effects, carb absorption and carb effects, counteraction effects, momentum and
// glucose prediction from effects. Informational only. It never doses: the dose-recommendation half of
// LoopAlgorithm (DoseMath, retrospective correction, temp basal and bolus recommendations, the algorithm
// entry point) was left out, so nothing here can suggest a dose. It depends on nothing.
import PackageDescription

let package = Package(
    name: "GlucoseEffects",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "GlucoseEffects", targets: ["GlucoseEffects"])
    ],
    targets: [
        .target(name: "GlucoseEffects"),
        .testTarget(
            name: "GlucoseEffectsTests",
            dependencies: ["GlucoseEffects"],
            resources: [.copy("Fixtures")]
        )
    ]
)
