// swift-tools-version: 6.0
// PeerLink: the private link between the phone and its paired Mac. PeerLink is the link itself, with no radio in
// it: pairing by a compared code, the encrypted session and the framing, over any ordered byte stream. MacCentral
// is the phone's Bluetooth end, one central shared by a link for each Mac, each a transport under a watch link (WatchLink)
// as the Connect IQ adapter is.
//
// The cryptography is CryptoKit's: Curve25519, HPKE (RFC 9180), HKDF and HMAC with SHA-256.
import PackageDescription

let package = Package(
    name: "PeerLink",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PeerLink", targets: ["PeerLink"]),
        .library(name: "MacCentral", targets: ["MacCentral"])
    ],
    dependencies: [
        .package(path: "../faBolusCore"),
        .package(path: "../RemoteProtocol"),
        .package(path: "../WatchLink")
    ],
    targets: [
        .target(name: "PeerLink", dependencies: ["faBolusCore"]),
        .target(
            name: "MacCentral",
            dependencies: ["PeerLink", "RemoteProtocol", .product(name: "WatchLink", package: "WatchLink")]),
        .testTarget(name: "PeerLinkTests", dependencies: ["PeerLink", "faBolusCore"])
    ]
)
