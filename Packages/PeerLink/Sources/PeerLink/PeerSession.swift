import CryptoKit
import Foundation

/// One connection between the paired devices, from the first byte to its end: proves each side to the other, then
/// carries messages, each once, in order, unread and unaltered.
///
/// Each side makes a key for this connection alone and sends it in a hello. Each then encrypts to the other's
/// connection key with HPKE, authenticated by its own pairing key and by the secret the pair shares. So a stranger
/// in between learns nothing and can say nothing, a recording of an earlier connection opens nothing, and keys
/// taken from a device later don't open an earlier recording. HPKE numbers the messages: one lost, repeated or
/// moved fails to open, and the connection is dropped. Until the other side's first message opens, it is nobody.
public struct PeerSession {
    public enum Event: Equatable, Sendable {
        case send(Data)
        /// The other side is the paired device. Messages may go.
        case authenticated
        case message(Data)
        /// The other side has no session here: the phone starts a new one.
        case resetAsked
    }

    static let version: UInt8 = 1
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    /// The first message each side sends, which shows its keys work.
    private static let ready = Data("ready".utf8)

    private let peer: PairedPeer
    private let connectionKey = Curve25519.KeyAgreement.PrivateKey()
    private var peerConnectionKey: Curve25519.KeyAgreement.PublicKey?
    private var reader = FrameReader()
    private var sender: HPKE.Sender?
    private var recipient: HPKE.Recipient?
    public private(set) var isAuthenticated = false

    public init(_ peer: PairedPeer) { self.peer = peer }

    /// What this side sends first. The phone opens; the Mac answers its hello.
    public var opening: Data? { peer.role == .phone ? hello : nil }

    private var hello: Data {
        Frame(kind: .hello, body: Data([Self.version]) + connectionKey.publicKey.rawRepresentation).encoded
    }

    public static var reset: Data { Frame(kind: .reset, body: Data()).encoded }

    /// Takes bytes in the order they came. An error ends the connection: nothing after it is read.
    public mutating func receive(_ bytes: Data) throws -> [Event] {
        var events: [Event] = []
        for frame in try reader.append(bytes) { events += try take(frame) }
        return events
    }

    /// Encrypts one message for the other side, once it has proved itself.
    public mutating func seal(_ message: Data) throws -> Data {
        guard isAuthenticated else { throw PeerLinkError.outOfOrder }
        return try sealed(message)
    }

    private mutating func take(_ frame: Frame) throws -> [Event] {
        switch frame.kind {
        case .hello:
            guard peerConnectionKey == nil else { throw PeerLinkError.outOfOrder }
            guard frame.body.first == Self.version else { throw PeerLinkError.otherVersion }
            let key = try Self.publicKey(Data(frame.body.dropFirst()))
            peerConnectionKey = key
            // Encrypted to the other side's key for this connection, so only it can open what follows, and only now.
            let sender = try HPKE.Sender(
                recipientKey: key, ciphersuite: Self.suite, info: try info(from: peer.role),
                authenticatedBy: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: peer.privateKey),
                presharedKey: SymmetricKey(data: peer.sharedSecret), presharedKeyIdentifier: Self.secretID)
            self.sender = sender
            var out = peer.role == .mac ? hello : Data()
            out += Frame(kind: .key, body: sender.encapsulatedKey).encoded
            out += try sealed(Self.ready)
            return [.send(out)]
        case .key:
            guard recipient == nil, peerConnectionKey != nil else { throw PeerLinkError.outOfOrder }
            do {
                recipient = try HPKE.Recipient(
                    privateKey: connectionKey, ciphersuite: Self.suite, info: try info(from: peer.role.other),
                    encapsulatedKey: frame.body, authenticatedBy: try Self.publicKey(peer.peerPublicKey),
                    presharedKey: SymmetricKey(data: peer.sharedSecret), presharedKeyIdentifier: Self.secretID)
            } catch { throw PeerLinkError.notAuthentic }
            return []
        case .sealed:
            guard recipient != nil else { throw PeerLinkError.outOfOrder }
            guard let message = try? recipient?.open(frame.body, authenticating: Data([FrameKind.sealed.rawValue]))
            else { throw PeerLinkError.notAuthentic }
            if isAuthenticated { return [.message(message)] }
            guard message == Self.ready else { throw PeerLinkError.notAuthentic }
            isAuthenticated = true
            return [.authenticated]
        case .reset: return [.resetAsked]
        case .pairHello, .pairCommit, .pairNonce, .pairConfirm: throw PeerLinkError.outOfOrder
        }
    }

    private mutating func sealed(_ message: Data) throws -> Data {
        guard sender != nil else { throw PeerLinkError.outOfOrder }
        // `sender!`: sealing moves its message counter on, which must happen in the stored value.
        let body = try sender!.seal(message, authenticating: Data([FrameKind.sealed.rawValue]))
        return Frame(kind: .sealed, body: body).encoded
    }

    private static let secretID = Data("faBolus link secret".utf8)

    /// What the messages from `role` are bound to: the two pairing keys and this connection's two, each in its
    /// place, and who is speaking.
    private func info(from role: PeerRole) throws -> Data {
        guard let theirs = peerConnectionKey?.rawRepresentation else { throw PeerLinkError.outOfOrder }
        let ours = connectionKey.publicKey.rawRepresentation
        let mine = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: peer.privateKey).publicKey
            .rawRepresentation
        let (phone, mac) =
            peer.role == .phone
            ? (mine + ours, peer.peerPublicKey + theirs)
            : (peer.peerPublicKey + theirs, mine + ours)
        return Data("faBolus link session".utf8) + Data([Self.version, role.rawValue]) + phone + mac
    }

    static func publicKey(_ bytes: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        guard bytes.count == 32, let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes) else {
            throw PeerLinkError.malformed
        }
        return key
    }
}
