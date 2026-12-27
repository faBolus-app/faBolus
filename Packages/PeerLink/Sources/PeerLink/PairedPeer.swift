import CryptoKit
import Foundation
import faBolusCore

/// Which end of the link this is. The two are never the same, so a message sent back at its sender opens nothing.
public enum PeerRole: UInt8, Sendable, Codable {
    case phone = 1
    case mac = 2
    var other: PeerRole { self == .phone ? .mac : .phone }
}

/// What pairing leaves on each side: this side's private key, the other's public key, and a secret only the two
/// share. Kept in the Keychain and nowhere else.
public struct PairedPeer: Sendable, Codable, Equatable {
    let role: PeerRole
    let privateKey: Data
    let peerPublicKey: Data
    let sharedSecret: Data
    /// The other device's name when it was paired, for Settings.
    public let peerName: String
    public let pairedAt: Date

    /// Names this pairing without giving anything of it away: a hash of the other side's public key. Two pairings with
    /// one Mac differ, as each makes new keys.
    public var fingerprint: String {
        SHA256.hash(data: Data("faBolus pairing".utf8) + peerPublicKey).prefix(8).map { String(format: "%02x", $0) }
            .joined()
    }

    /// The Bluetooth service this pair meets on. Made from their secret, so neither side finds another pair's, and
    /// what the Mac advertises doesn't say it runs faBolus.
    public var serviceID: UUID {
        let bytes = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sharedSecret), info: Data("faBolus link service".utf8),
            outputByteCount: 16
        ).withUnsafeBytes { Array($0) }
        // A version 8 (custom) UUID.
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6] & 0x0F | 0x80, bytes[7],
                bytes[8] & 0x3F | 0x80, bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}

/// One paired peer, in a secret store. A Mac has one, its iPhone; an iPhone has a place (`slot`) for each of its Macs.
public struct PairedPeerStore: Sendable {
    public static let keychainService = "com.fabolus.app.peerlink"
    private let account: String
    private let secrets: any SecretStore

    public init(secrets: any SecretStore = KeychainSecretStore(service: Self.keychainService), slot: Int = 0) {
        self.secrets = secrets
        // The first place has the name from when there was only one, so a Mac paired then stays paired.
        account = slot == 0 ? "paired-peer" : "paired-peer-\(slot + 1)"
    }

    public func load() -> PairedPeer? {
        guard let text = secrets.secret(for: account), let data = Data(base64Encoded: text) else { return nil }
        return try? JSONDecoder().decode(PairedPeer.self, from: data)
    }

    /// Replaces the peer before, whose keys then open nothing; `nil` forgets it.
    public func save(_ peer: PairedPeer?) throws {
        try secrets.setSecret(try peer.map { try JSONEncoder().encode($0).base64EncodedString() }, for: account)
    }
}
