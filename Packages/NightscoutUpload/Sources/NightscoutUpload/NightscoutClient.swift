import Foundation

/// Where records of one sort go on the site.
public enum NightscoutCollection: String, Codable, Sendable, CaseIterable {
    case treatments, entries, devicestatus, profile

    /// The permission a role needs for it, as Nightscout writes it.
    public var permission: String { "api:\(rawValue):create" }
}

public enum NightscoutFailure: Error, Hashable, Sendable {
    /// The work was stopped: background time ran out, or the user changed something.
    case cancelled
    case offline
    case unreachable
    case timedOut
    case insecure
    /// The token is wrong, was deleted, or isn't allowed to do this. Nightscout answers all three alike.
    case refused
    case mayNotAdd(NightscoutCollection)
    /// Something answered, but not a Nightscout: a sign-in page, or an error page in place of data.
    case notNightscout
    case redirected(to: String?)
    case tooOld(String)
    case server(Int)
    /// What was accepted couldn't be written down on this phone.
    case notSaved
    /// The site holds a dose that can't be read, or more in an hour than it can be asked for at once.
    case unclear

    public var message: String {
        switch self {
        case .cancelled: "Stopped before it finished."
        case .offline: "This iPhone is offline."
        case .unreachable: "The site can’t be reached."
        case .timedOut: "The site took too long to answer."
        case .insecure: "The site’s certificate can’t be trusted."
        case .refused: "The site refused the access token."
        case .mayNotAdd(let collection): "The token’s role is missing the permission \(collection.permission)."
        case .notNightscout: "The answer didn’t come from a Nightscout site."
        case .redirected(let host?): "The site has moved to \(host). Enter that address."
        case .redirected(nil): "The site sends faBolus to another address. Enter that one."
        case .tooOld(let version): "The site runs Nightscout \(version). Update it to 15.0.7 or newer."
        case .server(let code): "The site answered with error \(code)."
        case .notSaved: "What was sent couldn’t be noted on this iPhone."
        case .unclear: "The site has records faBolus can’t read, so nothing was sent."
        }
    }
}

extension NightscoutFailure {
    /// For a log: fixed words and the site's error number, never its address or anything it wrote.
    public var code: String {
        switch self {
        case .cancelled: "stopped"
        case .offline: "offline"
        case .unreachable: "unreachable"
        case .timedOut: "timed out"
        case .insecure: "certificate not trusted"
        case .refused: "token refused"
        case .mayNotAdd(let collection): "token may not add \(collection.rawValue)"
        case .notNightscout: "answer not from Nightscout"
        case .redirected: "redirected"
        case .tooOld: "Nightscout too old"
        case .server(let code): "error \(code)"
        case .notSaved: "not noted on this iPhone"
        case .unclear: "unreadable records on the site"
        }
    }
}

/// What a site says of itself.
public struct SiteStatus: Hashable, Sendable {
    public let version: String
    /// A treatment less than 10 minutes old makes the site snooze its own glucose alarms (its `treatmentnotify`), and
    /// basal alone brings one every few minutes. `nil` when it doesn't say.
    public let snoozesAlarms: Bool?
    /// Its CGM box is on (its `xdripjs`). `nil` when it doesn't say.
    public let showsSensor: Bool?

    public init(version: String, snoozesAlarms: Bool? = nil, showsSensor: Bool? = nil) {
        self.version = version
        self.snoozesAlarms = snoozesAlarms
        self.showsSensor = showsSensor
    }
}

/// What faBolus asks of a site: to add records, two questions when connecting, and before a fill what it holds of those
/// days. Nothing it returns is shown as glucose or insulin, and nothing it returns is a command.
public protocol NightscoutAPI: Sendable {
    /// What the site says of itself, when it accepts the token.
    func status() async throws(NightscoutFailure) -> SiteStatus
    /// Adds `body`, a JSON list of records. Returns only once the site has answered that it took them.
    func add(_ body: Data, to collection: NightscoutCollection) async throws(NightscoutFailure)
    /// Whether the site shows its data to anyone with the address; `nil` when that couldn't be told.
    func isOpenToAnyone() async -> Bool?
    /// Every treatment the site holds from `start` until `end`, whoever sent it. Throws unless all of them came.
    func treatments(from start: Date, to end: Date) async throws(NightscoutFailure) -> [SiteTreatment]
    /// The time of every CGM reading it holds from `start` until `end`. Throws unless all of them came.
    func readings(from start: Date, to end: Date) async throws(NightscoutFailure) -> [Date]
}

/// The requests, over HTTPS. The token goes in a header, never in the address.
public final class NightscoutClient: NSObject, NightscoutAPI, URLSessionTaskDelegate, @unchecked Sendable {
    // @unchecked Sendable: every stored property is set once, in `init`.
    private let site: NightscoutSite
    private let token: NightscoutToken
    private let session: URLSession

    /// Nightscout holds each request for 5 seconds after refusing one, so this leaves time for that.
    static let timeout: TimeInterval = 15

    public convenience init(site: NightscoutSite, token: NightscoutToken) {
        self.init(site: site, token: token, configuration: .ephemeral)
    }

    init(site: NightscoutSite, token: NightscoutToken, configuration: URLSessionConfiguration) {
        self.site = site
        self.token = token
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = 2 * Self.timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// Redirects aren't followed. The next address would get the token, and a request that adds records would arrive
    /// there as one that reads them and look as if it had worked.
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }

    public func status() async throws(NightscoutFailure) -> SiteStatus {
        struct Status: Decodable {
            struct Settings: Decodable { let enable: [String]? }
            let version: String
            let settings: Settings?
        }
        let data = try await answer("GET", "status.json")
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else { throw .notNightscout }
        let enabled = status.settings?.enable
        return SiteStatus(
            version: status.version, snoozesAlarms: enabled?.contains("treatmentnotify"),
            showsSensor: enabled?.contains("xdripjs"))
    }

    public func add(_ body: Data, to collection: NightscoutCollection) async throws(NightscoutFailure) {
        _ = try await answer("POST", collection.rawValue, body: body)
    }

    public func isOpenToAnyone() async -> Bool? {
        do throws(NightscoutFailure) {
            _ = try await answer("GET", "entries.json", query: [.init(name: "count", value: "1")], signedIn: false)
            return true
        } catch {
            return error == .refused ? false : nil
        }
    }

    /// The most asked for at once.
    static let most = 5000

    public func treatments(from start: Date, to end: Date) async throws(NightscoutFailure) -> [SiteTreatment] {
        // Nightscout keeps these times as text and compares them so. It writes them in one zone, but a record put in the
        // database another way may be dated in another, up to a day off: `SiteRecords` is read with a day to spare.
        var found: [SiteTreatment] = []
        for item in try await all("treatments", "created_at", from: start, to: end, NightscoutTime.text) {
            if let treatment = try SiteTreatment(item) { found.append(treatment) }
        }
        return found
    }

    public func readings(from start: Date, to end: Date) async throws(NightscoutFailure) -> [Date] {
        try await all("entries", "date", from: start, to: end) { "\(NightscoutTime.milliseconds($0))" }
            .filter { $0["sgv"] != nil }.compactMap { NightscoutTime.date($0["date"]) }
    }

    /// Every record of `collection` between the two times. An answer as long as the most asked for may lack some, so the
    /// time is then halved.
    private func all(
        _ collection: String, _ time: String, from start: Date, to end: Date, _ text: (Date) -> String
    ) async throws(NightscoutFailure) -> [[String: Any]] {
        let data = try await answer(
            "GET", "\(collection).json",
            query: [
                .init(name: "count", value: "\(Self.most)"), .init(name: "find[\(time)][$gte]", value: text(start)),
                .init(name: "find[\(time)][$lt]", value: text(end))
            ])
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw .notNightscout
        }
        guard list.count >= Self.most else { return list }
        guard end.timeIntervalSince(start) > 3600 else { throw .unclear }
        let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
        let first = try await all(collection, time, from: start, to: middle, text)
        return first + (try await all(collection, time, from: middle, to: end, text))
    }

    /// The answer's body, which is JSON: a sign-in page or a proxy's error page can come with a code that says all
    /// went well, and must never count as records taken.
    private func answer(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, signedIn: Bool = true
    ) async throws(NightscoutFailure) -> Data {
        guard let url = site.url(path, query: query) else { throw .unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if signedIn { request.setValue(token.value, forHTTPHeaderField: "api-secret") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: self) } catch {
            throw Self.failure(error)
        }
        guard let http = response as? HTTPURLResponse else { throw .notNightscout }
        switch http.statusCode {
        case 200..<300:
            guard (try? JSONSerialization.jsonObject(with: data)) != nil else { throw .notNightscout }
            return data
        case 300..<400:
            let next = http.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: url) }
            throw .redirected(to: next?.host())
        case 401, 403: throw .refused
        case 404: throw .notNightscout
        default: throw .server(http.statusCode)
        }
    }

    static func failure(_ error: any Error) -> NightscoutFailure {
        if error is CancellationError { return .cancelled }
        guard let error = error as? URLError else { return .unreachable }
        switch error.code {
        case .cancelled: return .cancelled
        case .timedOut: return .timedOut
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
            .appTransportSecurityRequiresSecureConnection:
            return .insecure
        default: return .unreachable
        }
    }
}

/// What connecting found out about a site.
public struct SiteCheck: Hashable, Sendable {
    public let version: String
    /// `nil` when it couldn't be told.
    public let openToAnyone: Bool?
    public let snoozesAlarms: Bool?
    public let showsSensor: Bool?

    public init(
        version: String, openToAnyone: Bool?, snoozesAlarms: Bool? = nil, showsSensor: Bool? = nil
    ) {
        self.snoozesAlarms = snoozesAlarms
        self.showsSensor = showsSensor
        self.version = version
        self.openToAnyone = openToAnyone
    }

    /// In this order: an empty list crashes a Nightscout too old to use, so its version is asked for first. A list with
    /// nothing in it writes nothing, and shows whether the token may add to each collection.
    public static func run(_ api: any NightscoutAPI) async throws(NightscoutFailure) -> SiteCheck {
        let status = try await api.status(), version = status.version
        guard let known = NightscoutVersion(version) else { throw .notNightscout }
        guard known >= .oldest else { throw .tooOld(version) }
        for collection in NightscoutCollection.allCases {
            do throws(NightscoutFailure) { try await api.add(Data("[]".utf8), to: collection) } catch {
                throw error == .refused ? .mayNotAdd(collection) : error
            }
        }
        return SiteCheck(
            version: version, openToAnyone: await api.isOpenToAnyone(), snoozesAlarms: status.snoozesAlarms,
            showsSensor: status.showsSensor)
    }
}
