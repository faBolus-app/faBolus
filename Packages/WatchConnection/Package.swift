// swift-tools-version: 6.0
// WatchConnection: the link between the iPhone app and its Apple Watch app, both ends. Connectivity is WatchConnectivity
// behind a protocol a test can stand in for. AppleWatchTransport is the phone's end, a transport under the watch link
// (WatchLink) as the Connect IQ adapter is. PhoneConnection is the watch's, a transport under RemoteClient. OwnGlucose is
// what the watch shows with no phone to ask: a reading from the Dexcom sensor or from Dexcom Share.
//
// WatchConnectivity joins only the paired watch's copy of this app, so there is no pairing code here. What asks for
// something (a bolus, a cancel, an alert's answer) goes live or not at all: nothing is ever left in a queue.
import PackageDescription

let package = Package(
    name: "WatchConnection",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [
        .library(name: "Connectivity", targets: ["Connectivity"]),
        .library(name: "AppleWatchTransport", targets: ["AppleWatchTransport"]),
        .library(name: "PhoneConnection", targets: ["PhoneConnection"]),
        .library(name: "OwnGlucose", targets: ["OwnGlucose"])
    ],
    dependencies: [
        .package(path: "../RemoteProtocol"),
        .package(path: "../faBolusCore"),
        .package(path: "../WatchLink"),
        .package(path: "../RemoteClient"),
        .package(path: "../ShareClient"),
        .package(path: "../GlucoseSources"),
        // For the tests: the phone's real app model over the scripted pump.
        .package(path: "../PhoneApp"),
        .package(path: "../PumpSession"),
        // The version every faBolus package pins (PumpSession's Package.swift).
        .package(url: "https://github.com/faBolus-app/TandemKit.git", exact: "0.24.0")
    ],
    targets: [
        .target(name: "Connectivity", dependencies: ["RemoteProtocol"]),
        .target(
            name: "AppleWatchTransport",
            dependencies: [
                "Connectivity", "RemoteProtocol", "faBolusCore", .product(name: "WatchLink", package: "WatchLink")
            ]),
        .target(
            name: "PhoneConnection",
            dependencies: [
                "Connectivity", "RemoteProtocol", .product(name: "RemoteClient", package: "RemoteClient")
            ]),
        // The watch's own look at the sensor and at Dexcom Share, with the sign-in the phone lends it.
        .target(
            name: "OwnGlucose",
            dependencies: [
                "Connectivity", "faBolusCore", "ShareClient", "GlucoseSources",
                .product(name: "WatchContent", package: "RemoteClient"),
                .product(name: "RemoteContent", package: "RemoteClient"),
                .product(name: "StatusContent", package: "PhoneApp")
            ]),
        .testTarget(
            name: "WatchConnectionTests",
            dependencies: [
                "Connectivity", "AppleWatchTransport", "PhoneConnection", "OwnGlucose", "RemoteProtocol",
                "faBolusCore", "ShareClient", "GlucoseSources",
                .product(name: "WatchLink", package: "WatchLink"),
                .product(name: "RemoteHost", package: "WatchLink"),
                .product(name: "RemoteClient", package: "RemoteClient"),
                .product(name: "WatchContent", package: "RemoteClient"),
                .product(name: "PhoneApp", package: "PhoneApp"),
                .product(name: "PumpScript", package: "PumpSession"),
                .product(name: "TandemMessages", package: "TandemKit")
            ])
    ]
)
