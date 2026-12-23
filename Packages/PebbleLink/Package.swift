// swift-tools-version: 6.0
// PebbleLink: the private link between the phone and a Pebble that runs faBolus's firmware. CFabolusLink is its
// logic, the same C file the firmware compiles, and PebbleLink the phone's end of it; both are copied from
// faBolusPebble (scripts/sync-pebble-link.sh) and changed there. PebbleTransport puts it under the watch link
// (WatchLink), as the Connect IQ adapter is.
//
// TandemKit is pinned to the release PumpSession pins; only its EC-JPAKE is used.
import PackageDescription

let package = Package(
    name: "PebbleLink",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PebbleLink", targets: ["PebbleLink"]),
        .library(name: "PebbleTransport", targets: ["PebbleTransport"])
    ],
    dependencies: [
        .package(path: "../faBolusCore"),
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
                "PebbleLink", "faBolusCore", "RemoteProtocol", .product(name: "WatchLink", package: "WatchLink")
            ]),
        .testTarget(
            name: "PebbleTransportTests",
            dependencies: [
                "PebbleTransport", "PebbleLink", "faBolusCore", "RemoteProtocol",
                .product(name: "WatchLink", package: "WatchLink")
            ])
    ]
)
