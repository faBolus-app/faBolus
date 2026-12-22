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

/// The one paired peer, in a secret store.
public struct PairedPeerStore: Sendable {
    public static let keychainService = "com.fabolus.app.peerlink"
    private static let account = "paired-peer"
    private let secrets: any SecretStore

    public init(secrets: any SecretStore = KeychainSecretStore(service: Self.keychainService)) {
        self.secrets = secrets
    }

    public func load() -> PairedPeer? {
        guard let text = secrets.secret(for: Self.account), let data = Data(base64Encoded: text) else { return nil }
        return try? JSONDecoder().decode(PairedPeer.self, from: data)
    }

    /// Replaces the peer before, whose keys then open nothing; `nil` forgets it.
    public func save(_ peer: PairedPeer?) throws {
        try secrets.setSecret(try peer.map { try JSONEncoder().encode($0).base64EncodedString() }, for: Self.account)
    }
}
