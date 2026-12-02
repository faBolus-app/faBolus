import CryptoKit
import Foundation
import Synchronization

/// A paired bridge: where it is, and the certificate it showed when it was paired.
public struct HueBridgeConfig: Sendable, Hashable, Codable {
    /// The bridge's address on the local network (an IP address, or a host name).
    public var host: String
    /// The bridge's id from its config (16 hex digits), when it gave one.
    public var bridgeID: String?
    public var name: String?
    /// The SHA-256 of the leaf certificate's DER bytes seen at pairing. Every later connection must show
    /// the same certificate.
    public var certificateSHA256: Data

    public init(host: String, bridgeID: String?, name: String?, certificateSHA256: Data) {
        self.host = host
        self.bridgeID = bridgeID
        self.name = name
        self.certificateSHA256 = certificateSHA256
    }
}

/// The trust decision for the bridge's TLS certificate.
///
/// The bridge serves HTTPS with a certificate from Signify's private CA, or a self-signed one on bridges
/// not yet updated, and its address is a local IP, so no public CA can vouch for it. faBolus trusts the
/// certificate it sees when the user pairs (when they also press the bridge's button, so the bridge is
/// in their hands), and from then on accepts only that one. A different certificate is refused and
/// reported, never accepted quietly.
final class HueTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    enum Mode: Sendable {
        /// Pairing: accept the certificate and remember it.
        case learn
        case pinned(Data)
    }

    struct Seen: Sendable {
        var sha256: Data
        var commonName: String?
    }

    let mode: Mode
    private let state = Mutex<(seen: Seen?, mismatches: Int)>((nil, 0))

    init(mode: Mode) { self.mode = mode }

    var seen: Seen? { state.withLock { $0.seen } }
    /// How many connections were refused for showing another certificate, so a request can tell whether its
    /// own failure was one.
    var mismatches: Int { state.withLock { $0.mismatches } }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (
        URLSession.AuthChallengeDisposition, URLCredential?
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust,
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        else { return (.performDefaultHandling, nil) }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = Data(SHA256.hash(data: der))
        var name: CFString?
        SecCertificateCopyCommonName(leaf, &name)
        switch mode {
        case .learn:
            state.withLock { $0.seen = Seen(sha256: digest, commonName: name as String?) }
            return (.useCredential, URLCredential(trust: trust))
        case .pinned(let expected):
            guard digest == expected else {
                state.withLock { $0.mismatches += 1 }
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.useCredential, URLCredential(trust: trust))
        }
    }
}

/// Requests to one bridge, with its certificate pinned.
struct HueTransport: Sendable {
    let host: String
    let session: URLSession
    let trust: HueTrustDelegate

    init(host: String, mode: HueTrustDelegate.Mode) {
        self.host = host
        trust = HueTrustDelegate(mode: mode)
        let configuration = URLSessionConfiguration.ephemeral
        // A bridge that doesn't answer fails fast: the lights are a convenience and must never hold anything.
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
    }

    func url(_ path: String) throws(HueFailure) -> URL {
        // An IPv6 literal goes in brackets.
        let authority = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard let url = URL(string: "https://\(authority)\(path)") else { throw .unreachable }
        return url
    }

    func request(
        _ method: String, _ path: String, key: String? = nil, body: Data? = nil
    ) async throws(HueFailure) -> Data {
        var request = URLRequest(url: try url(path))
        request.httpMethod = method
        if let key { request.setValue(key, forHTTPHeaderField: "hue-application-key") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        let mismatchesBefore = trust.mismatches
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if trust.mismatches > mismatchesBefore { throw .certificateChanged }
            throw .unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw .unreachable }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw .unauthorized
        case 429, 503: throw .rateLimited
        case 404: throw .targetMissing("A light, room or zone")
        default:
            // CLIP v2 puts its reason in the body's errors.
            let reason = (try? JSONDecoder().decode(ClipV2.Envelope<ClipV2.Ref>.self, from: data))?.errors?.first?
                .description
            throw .bridge(reason ?? "HTTP \(http.statusCode)")
        }
    }

    func invalidate() { session.invalidateAndCancel() }
}

/// The CLIP v2 client for a paired bridge.
public final class HueHTTPClient: HueBridgeAPI {
    let transport: HueTransport
    let key: String

    public init(bridge: HueBridgeConfig, key: String) {
        transport = HueTransport(host: bridge.host, mode: .pinned(bridge.certificateSHA256))
        self.key = key
    }

    deinit { transport.invalidate() }

    public func inventory() async throws(HueFailure) -> HueInventory {
        let lights = try ClipV2.decode(ClipV2.Light.self, from: try await get("light"))
        let rooms = try ClipV2.decode(ClipV2.Group.self, from: try await get("room"))
        let zones = try ClipV2.decode(ClipV2.Group.self, from: try await get("zone"))
        let devices = try ClipV2.decode(ClipV2.Device.self, from: try await get("device"))
        return ClipV2.inventory(lights: lights, rooms: rooms, zones: zones, devices: devices)
    }

    public func send(_ command: HueCommand, to resource: HueResourceRef) async throws(HueFailure) {
        let data = try await transport.request(
            "PUT", "/clip/v2/resource/\(resource.kind.rawValue)/\(resource.id)", key: key, body: command.body)
        _ = try ClipV2.decode(ClipV2.Ref.self, from: data)
    }

    private func get(_ type: String) async throws(HueFailure) -> Data {
        try await transport.request("GET", "/clip/v2/resource/\(type)", key: key)
    }
}

/// Pairing: the bridge hands out an application key only while its link button has been pressed.
public enum HuePairing {
    public enum Outcome: Sendable, Hashable {
        case paired(HueBridgeConfig, key: String)
        /// The bridge answered that its button hasn't been pressed (CLIP error 101).
        case pressLinkButton
    }

    /// faBolus's name on the bridge's list of apps (`app#device`).
    public static let deviceType = "faBolus#iPhone"

    /// Asks the bridge at `host` for a key, trusting and remembering the certificate it shows.
    public static func pair(host: String) async throws(HueFailure) -> Outcome {
        let transport = HueTransport(host: host, mode: .learn)
        defer { transport.invalidate() }
        // The unauthenticated config names the bridge; an older or odd bridge may not, which is no reason
        // to refuse it.
        let config = try? await transport.request("GET", "/api/0/config")
        let identity = config.flatMap { try? JSONDecoder().decode(BridgeConfig.self, from: $0) }
        let body = (try? JSONSerialization.data(withJSONObject: ["devicetype": deviceType])) ?? Data()
        let reply = try await transport.request("POST", "/api", body: body)
        guard let seen = transport.trust.seen else { throw .unreachable }
        // CLIP bridges name their certificate after their id. When both are known and disagree, the answer
        // didn't come from that bridge: refuse rather than pin it.
        if let id = identity?.bridgeid?.lowercased(), let name = seen.commonName?.lowercased(), !id.isEmpty,
            !name.contains(id), !id.contains(name)
        {
            throw .bridge("its certificate is for \(name), not bridge \(id)")
        }
        switch try parsePairingReply(reply) {
        case .some(let key):
            let bridge = HueBridgeConfig(
                host: host, bridgeID: identity?.bridgeid?.lowercased(), name: identity?.name,
                certificateSHA256: seen.sha256)
            return .paired(bridge, key: key)
        case .none:
            return .pressLinkButton
        }
    }

    struct BridgeConfig: Decodable {
        var name: String?
        var bridgeid: String?
    }

    private struct Item: Decodable {
        struct Success: Decodable { var username: String? }
        struct Failure: Decodable {
            var type: Int
            var description: String?
        }
        var success: Success?
        var error: Failure?
    }

    /// The key, or `nil` when the link button hasn't been pressed. The bridge answers HTTP 200 either way,
    /// so the body decides.
    static func parsePairingReply(_ data: Data) throws(HueFailure) -> String? {
        guard let items = try? JSONDecoder().decode([Item].self, from: data), let first = items.first else {
            throw .bridge("an answer faBolus can't read")
        }
        if let key = first.success?.username, !key.isEmpty { return key }
        if let error = first.error {
            if error.type == 101 { return nil }
            throw .bridge(error.description ?? "error \(error.type)")
        }
        throw .bridge("an answer faBolus can't read")
    }
}
