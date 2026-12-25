import Foundation
import RemoteProtocol
import ShareClient
import StatusContent
import Testing
import faBolusCore

@testable import AppleWatchTransport
@testable import Connectivity
@testable import OwnGlucose
@testable import PhoneConnection
@testable import WatchContent
@testable import WatchLink

/// Dexcom Share as a test scripts it.
private final class ScriptedShare: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Result<[OwnGlucose.Value], any Error>] = []
    private var count = 0
    var asked: Int { lock.withLock { count } }
    func says(_ answer: Result<[OwnGlucose.Value], any Error>) { lock.withLock { answers.append(answer) } }
    func fetch(_ account: GlucoseLogin.Account) throws -> [OwnGlucose.Value] {
        try lock.withLock {
            count += 1
            return try (answers.count > 1 ? answers.removeFirst() : answers.first ?? .success([])).get()
        }
    }
}

private final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func secret(for account: String) -> String? { lock.withLock { values[account] } }
    func setSecret(_ value: String?, for account: String) throws { lock.withLock { values[account] = value } }
}

/// The watch's own reading: when it asks, what it makes of the answer, and that it stops when it should.
@MainActor
@Suite struct OwnGlucoseTests {
    @MainActor
    final class Rig {
        fileprivate let share = ScriptedShare()
        fileprivate let secrets = MemorySecrets()
        let defaults: UserDefaults
        private let suite = "own-glucose-\(UUID().uuidString)"
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        private(set) var own: OwnGlucose!

        init(login: Bool = true) {
            defaults = UserDefaults(suiteName: suite)!
            relaunch()
            if login { own.take(.init(revision: 5, account: Self.account)) }
        }
        deinit { UserDefaults().removePersistentDomain(forName: suite) }

        static let account = GlucoseLogin.Account(username: "u", password: "p", server: KnownShareServers.US.rawValue)

        func relaunch() {
            let share = share
            own = OwnGlucose(
                logins: LoginStore(secrets: secrets), store: OwnReadingStore(defaults: defaults), defaults: defaults,
                clock: { [weak self] in self?.date ?? .distantPast }, fetch: { try share.fetch($0) })
        }
        func reading(_ mgdl: Int, _ secondsAgo: TimeInterval) -> OwnGlucose.Value {
            .init(mgdl: mgdl, trend: 4, measuredAt: date.addingTimeInterval(-secondsAgo))
        }
    }

    @Test func itAsksOnlyWhenANewerReadingShouldBeThere() async {
        let rig = Rig()
        rig.share.says(.success([rig.reading(130, 60), rig.reading(120, 360)]))
        await rig.own.readIfDue(known: rig.date.addingTimeInterval(-100))
        #expect(rig.share.asked == 0, "the phone's is new enough")
        await rig.own.readIfDue(known: rig.date.addingTimeInterval(-900))
        #expect(rig.share.asked == 1 && rig.own.reading?.glucose.value.mgdl == 130, "the newest of them")
        rig.date += 61
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 1, "its own is new enough")
        rig.date += 300
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 2)
    }

    /// With nothing newer to be had it asks less and less often, across a relaunch too.
    @Test func itWaitsLongerEachTimeNothingComes() async {
        let rig = Rig()
        var asked: [Int] = []
        for second in 0..<1200 {
            let before = rig.share.asked
            await rig.own.readIfDue(known: nil)
            if rig.share.asked > before { asked.append(second) }
            if second == 100 { rig.relaunch() }
            rig.date += 1
        }
        #expect(asked.first == 0 && asked.count <= 7, "\(asked)")
    }

    /// Wrong a few times more, and Dexcom locks the account for the phone as well.
    @Test func aRefusedSignInIsNotTriedAgain() async {
        let rig = Rig()
        rig.share.says(.failure(ShareError.loginError(errorCode: "AccountPasswordInvalid")))
        for _ in 0..<5 {
            await rig.own.readIfDue(known: nil)
            rig.date += 7200
        }
        rig.relaunch()
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 1 && rig.own.isRefused && !rig.own.isOn)
        rig.own.take(.init(revision: 6, account: Rig.account))
        #expect(!rig.own.isRefused)
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 2, "a new one is")
    }

    @Test func aLockedAccountIsLeftAloneForAnHour() async {
        let rig = Rig()
        rig.share.says(.failure(ShareError.loginError(errorCode: "SSO_AuthenticateMaxAttemptsExceeed")))
        for _ in 0..<59 {
            await rig.own.readIfDue(known: nil)
            rig.date += 60
        }
        #expect(rig.share.asked == 1)
    }

    /// Once the phone takes it back nothing is left, and an older message can't bring it back.
    @Test func whatWasTakenBackStaysGone() async {
        let rig = Rig()
        rig.share.says(.success([rig.reading(130, 60)]))
        await rig.own.readIfDue(known: nil)
        rig.own.take(.init(revision: 6, account: nil))
        #expect(rig.own.reading == nil && !rig.own.isOn)
        #expect(OwnReadingStore(defaults: rig.defaults).load() == nil)
        #expect(LoginStore(secrets: rig.secrets).login?.account == nil)
        rig.own.take(.init(revision: 5, account: Rig.account))
        rig.date += 7200
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 1 && !rig.own.isOn)
    }

    /// The Keychain can outlast a deleted app; what was lent to it doesn't.
    @Test func anotherInstallStartsWithNone() {
        let rig = Rig()
        rig.relaunch()
        #expect(rig.own.isOn, "an ordinary relaunch keeps it")
        for key in rig.defaults.dictionaryRepresentation().keys { rig.defaults.removeObject(forKey: key) }
        rig.relaunch()
        #expect(!rig.own.isOn && LoginStore(secrets: rig.secrets).login == nil)
    }

    /// Share says LOW and HIGH with a number past each end; its error numbers are no reading.
    @Test(arguments: [(39, "LOW"), (401, "HIGH"), (40, "40"), (400, "400"), (5, nil), (0, nil), (600, nil)])
    func theEndsOfTheScale(mgdl: Int, text: String?) {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let own = OwnReading(mgdl: mgdl, trend: nil, measuredAt: at, receivedAt: at)
        #expect(own.map { GlucoseFace(OwnReading.fill(nil, with: $0, at: at), at: at).text } == text)
    }

    // MARK: Shown beside the phone's

    @Test func thePhonesReadingComesFirstWhileItIsCurrent() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var phone = StatusSnapshot(publishedAt: at)
        phone.glucose = Observed(PumpGlucose(mgdl: 100, trend: .flat), measuredAt: at, receivedAt: at)
        let own = try #require(
            OwnReading(
                mgdl: 150, trend: .up, measuredAt: at.addingTimeInterval(300), receivedAt: at.addingTimeInterval(320)))
        let entries = FaceTimeline.entries(phone, own: own, now: at.addingTimeInterval(330))
        let faces = entries.map { GlucoseFace($0.1, at: $0.0) }
        #expect(faces.first?.text == "100" && faces.first?.source == nil)
        // The phone's turns old by itself, and the watch's own takes over, then turns old too.
        let second = try #require(faces.dropFirst().first { $0.text == "150" })
        #expect(second.source == "Dexcom" && !second.isOld && second.trend == .up)
        #expect(faces.contains { $0.text == "150" && $0.isOld && $0.trend == nil })
        // Older than the phone's, it is never shown.
        phone.glucose?.measuredAt = at.addingTimeInterval(400)
        phone.glucose?.receivedAt = at.addingTimeInterval(400)
        let late = at.addingTimeInterval(1500)
        #expect(OwnReading.fill(phone, with: own, at: late)?.glucose?.value.mgdl == 100)
    }

    // MARK: Lending the sign-in

    private func connected(_ session: PhoneEndTests.Session, reachable: Bool) -> AppleWatchTransport {
        let transport = AppleWatchTransport(session: session)
        transport.start { _ in }
        session.change {
            $0.activated = true
            $0.paired = true
            $0.installed = true
            $0.reachable = reachable
        }
        return transport
    }

    @Test func aSignInGoesLiveOnlyAndOnce() {
        let session = PhoneEndTests.Session()
        let transport = connected(session, reachable: false)
        transport.glucoseLogin = .init(revision: 5, account: Rig.account)
        #expect(session.logins.isEmpty && session.kept.isEmpty)
        session.answers = false
        session.change { $0.reachable = true }
        #expect(session.logins.count == 1, "unanswered")
        session.answers = true
        session.change { $0.reachable = false }
        session.change { $0.reachable = true }
        session.change { $0.reachable = false }
        session.change { $0.reachable = true }
        #expect(session.logins.map(\.revision) == [5, 5], "answered, so not again")
        // The app was put on the watch again.
        session.change {
            $0.installed = false
            $0.reachable = false
        }
        session.change {
            $0.installed = true
            $0.reachable = true
        }
        #expect(session.logins.count == 3)
        withExtendedLifetime(transport) {}
    }

    /// What is left for a closed watch app never holds the password, and says at once when the sign-in ended.
    @Test func itsEndIsLeftForAClosedApp() throws {
        let session = PhoneEndTests.Session()
        let transport = connected(session, reachable: false)
        transport.glucoseLogin = .init(revision: 5, account: Rig.account)
        let status = StatusPayload(
            sentAt: 1_800_000_000, configRevision: "", pumpLink: .connected, bolusBlock: nil, activeBolus: nil,
            alerts: [])
        var link = WatchLinkState()
        link.status = status
        transport.linkChanged(link)
        let first = try #require(session.kept.last)
        #expect(first.loginEnded == nil && first.dictionary.keys.sorted() == ["status"])
        transport.glucoseLogin = .init(revision: 6, account: nil)
        let last = try #require(session.kept.last)
        #expect(session.kept.count == 2 && last.loginEnded == 6)
        #expect(KeptMessages(last.dictionary) == last)
        // And the watch's end hands it on.
        let watch = PhoneEndTests.Session()
        let phone = PhoneConnection(session: watch)
        var heard: [GlucoseLogin] = []
        phone.onLogin = { heard.append($0) }
        phone.start { _ in }
        watch.tell(.kept(last))
        #expect(heard == [.init(revision: 6, account: nil)])
    }
}
