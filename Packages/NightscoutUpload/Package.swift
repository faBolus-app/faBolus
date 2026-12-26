// swift-tools-version: 6.0
// NightscoutUpload: a copy of the pump's own records on the user's Nightscout site. It decides what the site should
// hold, compares that with what the site has accepted, and sends the rest. It depends on faBolusCore's types alone
// and nothing on the dose path, so it can't reach the pump, and it reads nothing from the site but answers about the
// connection and, before a fill, what the site already holds.
import PackageDescription

let package = Package(
    name: "NightscoutUpload",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "NightscoutUpload", targets: ["NightscoutUpload"])
    ],
    dependencies: [
        .package(path: "../faBolusCore")
    ],
    targets: [
        .target(name: "NightscoutUpload", dependencies: ["faBolusCore"]),
        .testTarget(
            name: "NightscoutUploadTests", dependencies: ["NightscoutUpload", "faBolusCore"],
            resources: [.copy("Fixtures")])
    ]
)
