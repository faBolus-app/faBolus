// swift-tools-version: 6.0
// RemoteClient: a remote's own side of the phone↔remote protocol, for a remote written in Swift (the Mac app and the
// Apple Watch app).
// What the phone last said and how old it is, the poll, the bolus being entered and the request sent, an unknown
// outcome's review and the alerts, as values tested without a transport; `RemoteClient` runs them over one.
// PhonePeripheral is the Mac's Bluetooth transport; the watch's is in WatchConnection. It asks; the phone decides and doses. It reaches no pump code: the dose it shows is a preview by the phone's
// own calculator (faBolusCore), which the phone works out again.
//
// The rules are the Garmin watch app's (faBolusGarmin `source/app`), so both remotes behave alike.
import PackageDescription

let package = Package(
    name: "RemoteClient",
    platforms: [.macOS(.v15), .watchOS(.v11)],
    products: [
        .library(name: "RemoteClient", targets: ["RemoteClient"]),
        .library(name: "PhonePeripheral", targets: ["PhonePeripheral"]),
        .library(name: "RemoteContent", targets: ["RemoteContent"]),
        .library(name: "MacContent", targets: ["MacContent"]),
        .library(name: "WatchContent", targets: ["WatchContent"])
    ],
    dependencies: [
        .package(path: "../RemoteProtocol"),
        .package(path: "../faBolusCore"),
        .package(path: "../PeerLink"),
        // StatusContent, the values the phone's own widgets show, for RemoteContent. For the tests, the phone's real app
        // model and host too, over the scripted pump: nothing the Mac or watch app links reaches them.
        .package(path: "../PhoneApp"),
        .package(path: "../WatchLink"),
        .package(path: "../PumpSession")
    ],
    targets: [
        .target(name: "RemoteClient", dependencies: ["RemoteProtocol", "faBolusCore"]),
        .target(
            name: "PhonePeripheral",
            dependencies: [
                "RemoteClient", "RemoteProtocol", "faBolusCore", .product(name: "PeerLink", package: "PeerLink")
            ]),
        // What the Mac and the watch both show of it: a bolus in words, the Details rows, each value's text.
        .target(
            name: "RemoteContent",
            dependencies: [
                "RemoteClient", "RemoteProtocol", "faBolusCore", .product(name: "StatusContent", package: "PhoneApp")
            ]),
        // What only the Mac app shows: the menu bar item, its settings and its own words.
        .target(
            name: "MacContent",
            dependencies: [
                "RemoteClient", "RemoteContent", "RemoteProtocol", "faBolusCore",
                .product(name: "StatusContent", package: "PhoneApp")
            ]),
        // What only the Apple Watch app shows, and which of its screens is up: the Garmin app's flow and words.
        .target(
            name: "WatchContent",
            dependencies: [
                "RemoteClient", "RemoteContent", "RemoteProtocol", "faBolusCore",
                .product(name: "StatusContent", package: "PhoneApp")
            ]),
        .testTarget(
            name: "WatchContentTests",
            dependencies: [
                "WatchContent", "RemoteClient", "RemoteContent", "RemoteProtocol", "faBolusCore",
                .product(name: "StatusContent", package: "PhoneApp")
            ]),
        .testTarget(
            name: "MacContentTests",
            dependencies: [
                "MacContent", "RemoteClient", "RemoteContent", "RemoteProtocol", "faBolusCore",
                .product(name: "StatusContent", package: "PhoneApp")
            ]),
        .testTarget(
            name: "RemoteClientTests",
            dependencies: [
                "RemoteClient", "RemoteContent", "MacContent", "RemoteProtocol", "faBolusCore",
                .product(name: "PhoneApp", package: "PhoneApp"),
                .product(name: "WatchLink", package: "WatchLink"),
                .product(name: "PumpScript", package: "PumpSession")
            ])
    ]
)
