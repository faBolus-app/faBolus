// swift-tools-version: 6.0
// HueLights: Philips Hue bulbs that show the current glucose band or the app's active alerts, over the
// bridge's local CLIP v2 API. Informational only: it reads what the app already shows and never stands in
// for the app's or the pump's own alerts. It depends on faBolusCore's types alone and nothing on the dose
// path, so it can't reach the pump.
import PackageDescription

let package = Package(
    name: "HueLights",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "HueLights", targets: ["HueLights"])
    ],
    dependencies: [
        .package(path: "../faBolusCore")
    ],
    targets: [
        .target(name: "HueLights", dependencies: ["faBolusCore"]),
        .testTarget(name: "HueLightsTests", dependencies: ["HueLights", "faBolusCore"])
    ]
)
