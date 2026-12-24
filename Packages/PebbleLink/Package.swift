// swift-tools-version: 6.0
// PebbleLink: the private link between the phone and a Pebble that runs faBolus's firmware. CFabolusLink is its
// logic, the same C file the firmware compiles, and PebbleLink the phone's end of it; both are copied from
// faBolusPebble (scripts/sync-pebble-link.sh) and changed there. PebbleTransport puts it under the watch link
// (WatchLink), as the Connect IQ adapter is, and PebblePump lets the session reach the pump through a watch that holds
// it (PumpSession's PumpLink).
//
// TandemKit is pinned to the release PumpSession pins; only its EC-JPAKE is used.
import PackageDescription

let package = Package(
    name: "PebbleLink",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PebbleLink", targets: ["PebbleLink"]),
        .library(name: "PebbleTransport", targets: ["PebbleTransport"]),
        .library(name: "PebblePump", targets: ["PebblePump"]),
        // For faBolusPebble's tests, which run the watch's own code against PumpSession.
        .library(name: "CFabolusLink", targets: ["CFabolusLink"])
    ],
    dependencies: [
        .package(path: "../faBolusCore"),
        .package(path: "../PumpSession"),
        .package(path: "../RemoteProtocol"),
        .package(path: "../WatchLink"),
        .package(url: "https://github.com/faBolus-app/TandemKit.git", exact: "0.23.0")
    ],
    targets: [
        .target(name: "CFabolusLink"),
        .target(
            name: "PebbleLink",
            dependencies: ["CFabolusLink", .product(name: "TandemAuth", package: "TandemKit")]),
        .target(
            name: "PebbleTransport",
            dependencies: [
                "PebbleLink", "PebblePump", "faBolusCore", "RemoteProtocol",
                .product(name: "WatchLink", package: "WatchLink")
            ]),
        .target(
            name: "PebblePump",
            dependencies: [
                "CFabolusLink", "faBolusCore", .product(name: "PumpSession", package: "PumpSession"),
                .product(name: "TandemMessages", package: "TandemKit"),
                .product(name: "TandemLink", package: "TandemKit"), .product(name: "TandemBLE", package: "TandemKit")
            ]),
        .testTarget(
            name: "PebblePumpTests",
            dependencies: [
                "PebblePump", "CFabolusLink", "faBolusCore", .product(name: "PumpSession", package: "PumpSession"),
                .product(name: "TandemMessages", package: "TandemKit"),
                .product(name: "TandemLink", package: "TandemKit"), .product(name: "TandemBLE", package: "TandemKit")
            ]),
        .testTarget(
            name: "PebbleTransportTests",
            dependencies: [
                "PebbleTransport", "PebbleLink", "PebblePump", "CFabolusLink", "faBolusCore", "RemoteProtocol",
                .product(name: "PumpSession", package: "PumpSession"),
                .product(name: "TandemMessages", package: "TandemKit"),
                .product(name: "TandemLink", package: "TandemKit"), .product(name: "TandemBLE", package: "TandemKit"),
                .product(name: "WatchLink", package: "WatchLink")
            ])
    ]
)
