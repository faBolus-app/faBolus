import CryptoKit
import Foundation

/// Pairing: each side makes its key, they swap them, and both show one six-digit code for the user to compare.
/// Nothing is kept until the user has said on both that the codes match.
///
/// The order is Bluetooth's own numeric comparison. The keys go first; then the Mac commits to a random number
/// before the phone sends its own, and only then shows it. Someone in between has to hold different keys with each
/// side, and can't choose its numbers to make the codes agree, because it learns the last number only after it is
/// bound: one guess in a million, and a wrong one shows as two different codes.
public struct PairingExchange {
    public enum Event: Equatable, Sendable {
        case send(Data)
        /// Show this code and ask whether the other device shows the same.
        case compare(code: String, peerName: String)
        /// Both users' answers are in and the pair is made. Store it.
        case paired(PairedPeer)
    }

    static let version: UInt8 = 1
    static let nonceLength = 32
    static let maxNameLength = 64

    private struct Hello: Equatable {
        var publicKey: Data
        var pairingKey: Data
        /// For the screen only.
        var name: String
        /// Exactly as sent: what both sides work the code out from.
        let body: Data

        init(publicKey: Data, pairingKey: Data, name: String) {
            self.publicKey = publicKey
            self.pairingKey = pairingKey
            self.name = name
            body = Data([PairingExchange.version]) + publicKey + pairingKey + Data(name.utf8)
        }

        init(_ body: Data) throws {
            guard body.first == PairingExchange.version else { throw PeerLinkError.otherVersion }
            guard body.count >= 65, body.count <= 65 + PairingExchange.maxNameLength * 4,
                let text = String(data: body.dropFirst(65), encoding: .utf8)
            else { throw PeerLinkError.malformed }
            publicKey = Data(body.dropFirst().prefix(32))
            pairingKey = Data(body.dropFirst(33).prefix(32))
            _ = try PeerSession.publicKey(publicKey)
            _ = try PeerSession.publicKey(pairingKey)
            name = Self.shown(text)
            self.body = body
        }

        /// Shown before anything about the sender is proved: one line of ordinary text, no longer than our own.
        private static func shown(_ text: String) -> String {
            let line = text.unicodeScalars.prefix { !CharacterSet.newlines.contains($0) }
                .filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0) }
            let name = String(String.UnicodeScalarView(line)).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? "the other device" : String(name.prefix(PairingExchange.maxNameLength))
        }
    }

    private let role: PeerRole
    private let key = Curve25519.KeyAgreement.PrivateKey()
    /// Used for this pairing alone, so the shared secret can't be worked out later from the kept keys.
    private let pairingKey = Curve25519.KeyAgreement.PrivateKey()
    private let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    private let hello: Hello
    private var reader = FrameReader()
    private var peerHello: Hello?
    private var commitment: Data?
    private var peerNonce: Data?
    private var secret: SymmetricKey?
    private var userAccepted = false
    private var peerAccepted = false
    private var finished = false
    private let now: Date

    public init(role: PeerRole, name: String, now: Date = Date()) {
        self.role = role
        self.now = now
        hello = Hello(
            publicKey: key.publicKey.rawRepresentation, pairingKey: pairingKey.publicKey.rawRepresentation,
            name: String(name.prefix(Self.maxNameLength)))
    }

    /// What this side sends first. The phone opens; the Mac answers its hello.
    public var opening: Data? { role == .phone ? Frame(kind: .pairHello, body: hello.body).encoded : nil }

    public mutating func receive(_ bytes: Data) throws -> [Event] {
        var events: [Event] = []
        for frame in try reader.append(bytes) { events += try take(frame) }
        return events
    }

    /// The user says the two codes match.
    public mutating func accept() throws -> [Event] {
        guard let secret, !userAccepted else { throw PeerLinkError.outOfOrder }
        userAccepted = true
        return [.send(Frame(kind: .pairConfirm, body: confirmation(of: role, secret)).encoded)] + finish()
    }

    private mutating func take(_ frame: Frame) throws -> [Event] {
        switch frame.kind {
        case .pairHello:
            guard peerHello == nil else { throw PeerLinkError.outOfOrder }
            let theirs = try Hello(frame.body)
            // Our own hello sent back at us.
            guard theirs.publicKey != hello.publicKey else { throw PeerLinkError.notAuthentic }
            peerHello = theirs
            guard role == .mac else { return [] }
            return [
                .send(
                    Frame(kind: .pairHello, body: hello.body).encoded
                        + Frame(kind: .pairCommit, body: commitment(to: nonce)).encoded)
            ]
        case .pairCommit:
            guard role == .phone, peerHello != nil, commitment == nil, frame.body.count == SHA256.byteCount else {
                throw PeerLinkError.outOfOrder
            }
            commitment = frame.body
            return [.send(Frame(kind: .pairNonce, body: nonce).encoded)]
        case .pairNonce:
            guard peerHello != nil, peerNonce == nil, frame.body.count == Self.nonceLength else {
                throw PeerLinkError.outOfOrder
            }
            if role == .phone {
                // The Mac was bound to this number before it saw ours.
                guard let commitment, commitment == self.commitment(to: frame.body) else {
                    throw PeerLinkError.notAuthentic
                }
            }
            peerNonce = frame.body
            secret = try sharedSecret()
            let compare = Event.compare(code: code, peerName: peerHello?.name ?? "")
            return role == .mac ? [.send(Frame(kind: .pairNonce, body: nonce).encoded), compare] : [compare]
        case .pairConfirm:
            guard let secret, !peerAccepted else { throw PeerLinkError.outOfOrder }
            guard
                HMAC<SHA256>.isValidAuthenticationCode(
                    frame.body, authenticating: confirmed(by: role.other), using: secret)
            else { throw PeerLinkError.notAuthentic }
            peerAccepted = true
            return finish()
        case .hello, .key, .sealed, .reset: throw PeerLinkError.outOfOrder
        }
    }

    private mutating func finish() -> [Event] {
        guard userAccepted, peerAccepted, !finished, let secret, let peerHello else { return [] }
        finished = true
        return [
            .paired(
                PairedPeer(
                    role: role, privateKey: key.rawRepresentation, peerPublicKey: peerHello.publicKey,
                    sharedSecret: secret.withUnsafeBytes { Data($0) }, peerName: peerHello.name, pairedAt: now))
        ]
    }

    // MARK: What each side works out

    /// Both hellos, the phone's first: every key and name the two swapped.
    private var transcript: Data {
        let theirs = peerHello?.body ?? Data()
        let (phone, mac) = role == .phone ? (hello.body, theirs) : (theirs, hello.body)
        return Data("faBolus link pairing".utf8) + SHA256.hash(data: phone) + SHA256.hash(data: mac)
    }

    private func commitment(to nonce: Data) -> Data {
        Data(SHA256.hash(data: Data("commit".utf8) + transcript + nonce))
    }

    private var nonces: Data {
        let theirs = peerNonce ?? Data()
        return role == .phone ? nonce + theirs : theirs + nonce
    }

    var code: String {
        let digest = SHA256.hash(data: Data("code".utf8) + transcript + nonces)
        // 64 bits over a million: every code as likely as any other.
        let number = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        return String(format: "%06llu", number)
    }

    private func sharedSecret() throws -> SymmetricKey {
        guard let peerHello else { throw PeerLinkError.outOfOrder }
        let kept = try key.sharedSecretFromKeyAgreement(with: PeerSession.publicKey(peerHello.publicKey))
        let once = try pairingKey.sharedSecretFromKeyAgreement(with: PeerSession.publicKey(peerHello.pairingKey))
        let material = kept.withUnsafeBytes { Data($0) } + once.withUnsafeBytes { Data($0) }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: material), salt: Data(SHA256.hash(data: transcript + nonces)),
            info: Data("faBolus link shared secret".utf8), outputByteCount: 32)
    }

    private func confirmed(by role: PeerRole) -> Data {
        Data("confirm".utf8) + Data([role.rawValue]) + transcript + nonces
    }

    private func confirmation(of role: PeerRole, _ secret: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: confirmed(by: role), using: secret))
    }
}

/// Where the pairing the user asked for stands. Beginning takes the exchange away, so there is none left to begin
/// again: the other side of a first go knows this side's secret number, and in a second could choose its own to give
/// any code. A pairing once begun ends as made or as failed.
enum PairingAsk {
    case none
    case waiting(PairingExchange)
    case begun

    var isUnderWay: Bool { if case .none = self { false } else { true } }
    var hasBegun: Bool { if case .begun = self { true } else { false } }

    /// The exchange, the one time.
    mutating func begin() -> PairingExchange? {
        guard case .waiting(let exchange) = self else { return nil }
        self = .begun
        return exchange
    }
}
