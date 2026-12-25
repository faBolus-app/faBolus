import Foundation

/// The user's own Nightscout site: where records go.
public struct NightscoutSite: Codable, Hashable, Sendable {
    public enum AddressProblem: Error, Hashable, Sendable {
        case unreadable, needsHTTPS

        public var message: String {
            switch self {
            case .unreadable: "That isn’t a web address."
            case .needsHTTPS: "The address must start with https://."
            }
        }
    }

    /// The address with no slash at its end.
    public let address: String

    public var host: String { URLComponents(string: address)?.host ?? address }

    /// From what the user typed or pasted. Anything after the site's own path is dropped, a token in the address
    /// among it: servers write addresses in their logs.
    public init(_ text: String) throws(AddressProblem) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
            var parts = URLComponents(string: text.contains("://") ? text : "https://\(text)"),
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil
        else { throw .unreadable }
        switch parts.scheme?.lowercased() {
        case "https": parts.scheme = "https"
        case "http" where Self.allowsHTTP(host): parts.scheme = "http"
        case "http": throw .needsHTTPS
        default: throw .unreadable
        }
        parts.query = nil
        parts.fragment = nil
        var path = parts.path
        if let api = path.range(of: "/api/") { path = String(path[..<api.lowerBound]) }
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        guard let address = parts.string else { throw .unreadable }
        self.address = address
    }

    /// Records travel unencrypted only to this machine, in debug builds, for a test site.
    private static func allowsHTTP(_ host: String) -> Bool {
        #if DEBUG
        return ["localhost", "127.0.0.1"].contains(host.lowercased())
        #else
        return false
        #endif
    }

    /// `path` under version 1 of the site's API.
    func url(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard var parts = URLComponents(string: "\(address)/api/v1/\(path)") else { return nil }
        if !query.isEmpty { parts.queryItems = query }
        return parts.url
    }
}

/// What lets faBolus add records: an access token with a role of its own. Never the site's API_SECRET, which can delete
/// everything on it.
public struct NightscoutToken: Hashable, Sendable {
    public let value: String

    public static let shapeMessage =
        "That isn’t an access token. One ends in a dash and 16 letters and numbers. Don’t use the API secret."

    /// `nil` when `text` isn't in the form Nightscout gives its access tokens, so a secret pasted by mistake is never
    /// sent or kept.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.wholeMatch(of: /[^\s-]*-[0-9a-fA-F]{16}/) != nil else { return nil }
        value = text
    }
}

/// The site's version, compared by its numbers.
struct NightscoutVersion: Comparable {
    let numbers: [Int]
    /// "-dev" and the like: from before the release its numbers name.
    let isEarly: Bool

    /// The first to match treatments on `identifier`. An older one can lose or double a bolus.
    static let oldest = NightscoutVersion(numbers: [15, 0, 7], isEarly: false)

    init(numbers: [Int], isEarly: Bool) {
        self.numbers = numbers
        self.isEarly = isEarly
    }

    init?(_ text: String) {
        let parts = text.split(separator: "-", maxSplits: 1)
        guard let numbers = parts.first?.split(separator: ".").map({ Int($0) }), numbers.count == 3 else { return nil }
        self.init(numbers: numbers.compactMap { $0 }, isEarly: parts.count > 1)
        guard self.numbers.count == 3 else { return nil }
    }

    static func < (a: Self, b: Self) -> Bool {
        a.numbers == b.numbers ? a.isEarly && !b.isEarly : a.numbers.lexicographicallyPrecedes(b.numbers)
    }
}
