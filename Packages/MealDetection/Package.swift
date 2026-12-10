// swift-tools-version: 6.0
// MealDetection: Loop's missed-meal detector, ported from LoopKit/Loop (MIT). It looks for a rise in
// glucose that insulin and the logged carbs don't explain and estimates the carbs behind it, and it
// decides whether a "possible missed meal" notification is due. Informational only: it never doses and
// never fills in a bolus; the app persists the last notification and posts it. It depends on
// GlucoseEffects and faBolusCore's types alone, so it can't reach the pump.
import PackageDescription

let package = Package(
    name: "MealDetection",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "MealDetection", targets: ["MealDetection"])
    ],
    dependencies: [
        .package(path: "../GlucoseEffects"),
        .package(path: "../faBolusCore")
    ],
    targets: [
        .target(name: "MealDetection", dependencies: ["GlucoseEffects", "faBolusCore"]),
        .testTarget(
            name: "MealDetectionTests",
            dependencies: ["MealDetection", "GlucoseEffects", "faBolusCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
