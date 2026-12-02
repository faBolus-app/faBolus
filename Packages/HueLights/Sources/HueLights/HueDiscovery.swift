import Foundation
import Network
import Synchronization

/// A bridge found on the local network.
public struct DiscoveredBridge: Sendable, Hashable, Identifiable {
    public var name: String
    public var host: String
    /// From the service's TXT record, when it has one.
    public var bridgeID: String?

    public var id: String { bridgeID ?? host }

    public init(name: String, host: String, bridgeID: String?) {
        self.name = name
        self.host = host
        self.bridgeID = bridgeID
    }
}

/// Finds bridges with Bonjour (`_hue._tcp`), on the local network only. Philips' cloud lookup is left out:
/// it would tell an outside service when the app looks, and the address can be typed in instead.
public enum HueDiscovery {
    public static let serviceType = "_hue._tcp"

    /// Browses for `seconds` and returns what answered, each resolved to an address.
    public static func browse(for seconds: Double = 4) async -> [DiscoveredBridge] {
        let found = Mutex<[NWBrowser.Result]>([])
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { results, _ in found.withLock { $0 = Array(results) } }
        browser.start(queue: .global(qos: .utility))
        try? await Task.sleep(for: .seconds(seconds))
        browser.cancel()
        let results = found.withLock { $0 }
        var bridges: [DiscoveredBridge] = []
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            var bridgeID: String?
            if case .bonjour(let txt) = result.metadata { bridgeID = txt["bridgeid"]?.lowercased() }
            guard let host = await resolve(result.endpoint) else { continue }
            bridges.append(DiscoveredBridge(name: name, host: host, bridgeID: bridgeID))
        }
        return bridges
    }

    /// The address behind a Bonjour service: a TCP connection resolves it, then is closed unused.
    static func resolve(_ endpoint: NWEndpoint) async -> String? {
        let connection = NWConnection(to: endpoint, using: .tcp)
        let once = Mutex(false)
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            @Sendable func finish(_ value: String?) {
                guard
                    once.withLock({ done in
                        defer { done = true }
                        return !done
                    })
                else { return }
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint else {
                        return finish(nil)
                    }
                    finish(address(host))
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { finish(nil) }
        }
    }

    static func address(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let ip): return "\(ip)".split(separator: "%").first.map(String.init)
        // A link-local IPv6 address needs its interface, which a URL can't carry well: skip it.
        case .ipv6(let ip): return ip.isLinkLocal ? nil : "\(ip)".split(separator: "%").first.map(String.init)
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }
}
