import Foundation
import Synchronization
import Testing

@testable import NightscoutUpload

/// Answers each request from a list, and keeps what was asked.
final class ScriptedSite: URLProtocol {
    struct Answer: Sendable {
        var code = 200
        var body = "[]"
        var headers: [String: String] = [:]
        var error: URLError.Code?
    }
    struct Asked: Sendable {
        let method: String
        let url: String
        let secret: String?
    }

    static let state = Mutex<(answers: [Answer], asked: [Asked])>(([], []))

    static func answering(_ answers: [Answer]) -> URLSessionConfiguration {
        state.withLock { $0 = (answers, []) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedSite.self]
        return configuration
    }

    static var asked: [Asked] { state.withLock { $0.asked } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let answer = Self.state.withLock { state in
            state.asked.append(
                Asked(
                    method: request.httpMethod ?? "", url: request.url?.absoluteString ?? "",
                    secret: request.value(forHTTPHeaderField: "api-secret")))
            return state.answers.isEmpty ? Answer(error: .badServerResponse) : state.answers.removeFirst()
        }
        if let error = answer.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: answer.code, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The address, the token, the requests and the checks made when connecting.
@Suite(.serialized) struct ClientTests {
    static let ok = ScriptedSite.Answer(body: #"{"status":"ok","version":"15.0.9"}"#)

    func client(_ answers: ScriptedSite.Answer...) throws -> NightscoutClient {
        NightscoutClient(
            site: try NightscoutSite("https://example.com/ns"),
            token: try #require(NightscoutToken("fabolus-0123456789abcdef")),
            configuration: ScriptedSite.answering(answers))
    }

    func failure(_ work: () async throws(NightscoutFailure) -> Void) async -> NightscoutFailure? {
        do throws(NightscoutFailure) { try await work() } catch { return error }
        return nil
    }

    @Test(arguments: [
        ("example.com", "https://example.com"), (" https://Example.com/ ", "https://Example.com"),
        ("https://example.com/?token=me-0123456789abcdef", "https://example.com"),
        ("https://example.com:8443/ns/api/v1/entries.json", "https://example.com:8443/ns"),
        ("http://127.0.0.1:1337", "http://127.0.0.1:1337")
    ]) func anAddressIsTakenAsPeoplePasteIt(_ text: String, _ address: String) throws {
        #expect(try NightscoutSite(text).address == address)
    }

    @Test func anAddressThatIsntEncryptedOrIsntOneIsRefused() {
        #expect(throws: NightscoutSite.AddressProblem.needsHTTPS) { try NightscoutSite("http://example.com") }
        for text in ["", "https://", "ftp://example.com", "https://me:secret@example.com", "not an address"] {
            #expect(throws: NightscoutSite.AddressProblem.unreadable, "\(text)") { try NightscoutSite(text) }
        }
    }

    @Test func onlyAnAccessTokenIsTaken() {
        #expect(NightscoutToken(" fabolus-0123456789abcdef\n")?.value == "fabolus-0123456789abcdef")
        for text in [
            "", "my secret pass", "MYAPISECRET12345", "fabolus-0123", "0123456789abcdef0123456789abcdef01234567"
        ] {
            #expect(NightscoutToken(text) == nil, "\(text)")
        }
    }

    @Test func versionsCompareByTheirNumbers() throws {
        let versions = ["14.2.6", "15.0.6", "15.0.7-dev", "15.0.7", "15.0.10", "15.1.0", "16.0.0"]
        let read = try versions.map { try #require(NightscoutVersion($0)) }
        #expect(read == read.sorted())
        #expect(read.filter { $0 >= .oldest }.count == 4)
        for text in ["", "15", "15.0", "a.b.c", "15.x.7"] { #expect(NightscoutVersion(text) == nil, "\(text)") }
    }

    @Test func theTokenGoesInAHeaderAndNeverInTheAddress() async throws {
        try await client(.init()).add(Data("[]".utf8), to: .treatments)
        let asked = try #require(ScriptedSite.asked.first)
        #expect(asked.method == "POST" && asked.url == "https://example.com/ns/api/v1/treatments")
        #expect(asked.secret == "fabolus-0123456789abcdef")
    }

    /// Any of these taken for "accepted" would lose records for good.
    @Test func onlyJSONFromTheSiteItselfCountsAsAccepted() async throws {
        let cases: [(ScriptedSite.Answer, NightscoutFailure)] = [
            (.init(body: "<html>Sign in to the Wi-Fi</html>"), .notNightscout), (.init(body: ""), .notNightscout),
            (.init(code: 401, body: "{}"), .refused), (.init(code: 404, body: "Not found"), .notNightscout),
            (.init(code: 502, body: "<html></html>"), .server(502)),
            (
                .init(code: 302, body: "[]", headers: ["Location": "https://other.example/x"]),
                .redirected(to: "other.example")
            ),
            (.init(error: .timedOut), .timedOut), (.init(error: .notConnectedToInternet), .offline),
            (.init(error: .serverCertificateUntrusted), .insecure), (.init(error: .cannotFindHost), .unreachable),
            (.init(error: .cancelled), .cancelled)
        ]
        for (answer, expected) in cases {
            let client = try client(answer)
            #expect(
                await failure { () async throws(NightscoutFailure) in try await client.add(Data(), to: .entries) }
                    == expected)
        }
    }

    @Test func aRedirectIsNeverFollowed() async throws {
        let client = try client()
        let url = try #require(URL(string: "https://other.example"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let next = await client.urlSession(
            .shared, task: URLSession.shared.dataTask(with: url), willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: url))
        #expect(next == nil)
    }

    @Test func aGoodSitePassesEveryCheckAndIsSentNoRecord() async throws {
        let client = try client(Self.ok, .init(), .init(), .init(), .init(), .init(code: 401, body: "{}"))
        let check = try await SiteCheck.run(client)
        #expect(check == SiteCheck(version: "15.0.9", openToAnyone: false))
        let asked = ScriptedSite.asked
        #expect(asked.map(\.method) == ["GET", "POST", "POST", "POST", "POST", "GET"])
        // Only the last one asks as anyone would.
        #expect(asked.map { $0.secret == nil } == [false, false, false, false, false, true])
    }

    @Test func anOlderSiteGetsTheStatusRequestAndNothingElse() async throws {
        let client = try client(.init(body: #"{"version":"15.0.6"}"#))
        #expect(
            await failure { () async throws(NightscoutFailure) in _ = try await SiteCheck.run(client) }
                == .tooOld("15.0.6"))
        #expect(ScriptedSite.asked.count == 1)
    }

    @Test func aMissingPermissionIsNamed() async throws {
        let client = try client(Self.ok, .init(), .init(code: 401, body: "{}"))
        let found = await failure { () async throws(NightscoutFailure) in _ = try await SiteCheck.run(client) }
        #expect(found == .mayNotAdd(.entries))
        #expect(found?.message.contains("api:entries:create") == true)
    }

    @Test func anOpenSiteIsNoticed() async throws {
        let client = try client(Self.ok, .init(), .init(), .init(), .init(), .init())
        #expect(
            try await SiteCheck.run(client)
                == SiteCheck(version: "15.0.9", openToAnyone: true))
    }

    @Test(
        arguments: [
            (#","settings":{"enable":["treatmentnotify","basal"]}"#, true, false),
            (#","settings":{"enable":["basal","xdripjs"]}"#, false, true),
            (#","settings":{}"#, nil, nil), ("", nil, nil)
        ] as [(String, Bool?, Bool?)]) func whatASiteHasOnIsNoticed(
            _ more: String, _ snoozes: Bool?, _ showsSensor: Bool?
        ) async throws
    {
        let status = try await client(.init(body: #"{"version":"15.0.9""# + more + "}")).status()
        #expect(status == SiteStatus(version: "15.0.9", snoozesAlarms: snoozes, showsSensor: showsSensor))
    }

    @Test func aFailedCheckIsNotAPrivateSite() async throws {
        let client = try client(Self.ok, .init(), .init(), .init(), .init(), .init(error: .timedOut))
        #expect(try await SiteCheck.run(client) == SiteCheck(version: "15.0.9", openToAnyone: nil))
    }

    // MARK: Reading before a fill

    @Test func aDoseIsReadHoweverAnotherAppWroteIt() async throws {
        let body = """
            [{"created_at":"2027-01-15T08:00:00.000Z","eventType":"Meal Bolus","insulin":"2.5","carbs":"30"},
             {"created_at":"2027-01-15T10:00:00+02:00","eventType":"Temp Basal","duration":30,"absolute":0},
             {"timestamp":"2027-01-15T08:00:00Z","eventType":"Combo Bolus","enteredinsulin":"4","relative":1.5,"duration":60},
             {"created_at":"2027-01-15T08:00:00Z","eventType":"Site Change","insulin":null,"carbs":null},
             {"eventType":"Note","notes":"no time at all"}]
            """
        let found = try await client(.init(body: body)).treatments(from: t0, to: minutes(60))
        #expect(found.count == 4 && Set(found.map(\.date)) == [t0])
        #expect(found.map(\.isDose) == [true, true, true, false])
        #expect(found[0].insulin == 2.5 && found[0].carbs == 30)
        #expect(found[1].isBasal && found[1].end == minutes(30) && found[2].insulin == 4 && found[2].end == minutes(60))
        let asked = try #require(ScriptedSite.asked.first)
        #expect(
            asked.method == "GET" && asked.url.contains("created_at") && asked.url.contains("2027-01-15T09:00:00.000Z"))
        #expect(asked.secret != nil)
    }

    /// A dose that can't be placed or counted must stop a fill, not go unseen.
    @Test(arguments: [
        #"{"eventType":"Meal Bolus","insulin":2}"#, #"{"created_at":"yesterday","carbs":20}"#,
        #"{"created_at":"2027-01-15T08:00:00Z","insulin":"two"}"#, #"{"created_at":null,"eventType":"Temp Basal"}"#
    ]) func aDoseThatCantBeReadIsAFailure(_ item: String) async throws {
        let client = try client(.init(body: "[\(item)]"))
        #expect(
            await failure { () async throws(NightscoutFailure) in
                _ = try await client.treatments(from: t0, to: minutes(9))
            }
                == .unclear)
    }

    /// An answer cut off at the most that was asked for is asked for again in halves.
    @Test func aFullAnswerIsNotTakenForAll() async throws {
        let full = ScriptedSite.Answer(body: "[" + Array(repeating: "{}", count: 5000).joined(separator: ",") + "]")
        let one = ScriptedSite.Answer(body: #"[{"sgv":100,"date":1800000000000},{"mbg":90,"date":1800000000000}]"#)
        #expect(try await client(full, one, .init()).readings(from: t0, to: minutes(120)) == [t0])
        #expect(ScriptedSite.asked.count == 3 && ScriptedSite.asked[1].url.contains("1800003600000"))
        let client = try client(full)
        #expect(
            await failure { () async throws(NightscoutFailure) in
                _ = try await client.readings(from: t0, to: minutes(60))
            }
                == .unclear)
    }
}
