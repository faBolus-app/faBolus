import Foundation
import GlucoseSources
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
    func fetch(_ account: DexcomAccess.Account) throws -> [OwnGlucose.Value] {
        try lock.withLock {
            count += 1
            return try (answers.count > 1 ? answers.removeFirst() : answers.first ?? .success([])).get()
        }
    }
}

private final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    /// As before the first unlock.
    var isLocked = false
    func secret(for account: String) -> String? { lock.withLock { isLocked ? nil : values[account] } }
    func setSecret(_ value: String?, for account: String) throws { lock.withLock { values[account] = value } }
}

/// The sensor's reader as a test scripts it.
private actor ScriptedSensor: GlucoseSource {
    nonisolated let id = "sensor"
    nonisolated let priority = 1
    nonisolated let connectionKind = GlucoseConnectionKind.localBLE
    private(set) var state = GlucoseSourceState(latest: nil, status: .idle)
    private(set) var starts = 0
    private(set) var stops = 0
    private var continuation: AsyncStream<GlucoseSourceState>.Continuation?

    func updates() -> AsyncStream<GlucoseSourceState> {
        let (stream, continuation) = AsyncStream<GlucoseSourceState>.makeStream()
        self.continuation = continuation
        return stream
    }
    private(set) var last = ""
    func start() async {
        // As a real one takes a moment.
        await Task.yield()
        starts += 1
        last = "start"
    }
    func stop() {
        stops += 1
        last = "stop"
    }
    func setPrimaryHealthy(_ healthy: Bool) {}
    func says(_ next: GlucoseSourceState) {
        state = next
        continuation?.yield(next)
    }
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
        fileprivate private(set) var source: ScriptedSensor!
        private(set) var made = 0

        init(login: Bool = true) {
            defaults = UserDefaults(suiteName: suite)!
            relaunch()
            if login { own.take(.init(revision: 5, account: Self.account)) }
        }
        deinit { UserDefaults().removePersistentDomain(forName: suite) }

        static let account = DexcomAccess.Account(username: "u", password: "p", server: KnownShareServers.US.rawValue)

        func relaunch() {
            let share = share
            source = ScriptedSensor()
            let source = source!
            made = 0
            let sensor = SensorReader(
                defaults: defaults, clock: { [weak self] in self?.date ?? .distantPast },
                make: { [weak self] in
                    self?.made += 1
                    return source
                })
            own = OwnGlucose(
                kept: AccessStore(secrets: secrets), store: OwnReadingStore(defaults: defaults), defaults: defaults,
                clock: { [weak self] in self?.date ?? .distantPast }, fetch: { try share.fetch($0) }, sensor: sensor)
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
        #expect(rig.share.asked == 1 && rig.own.isRefused && !rig.own.readsShare)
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
        #expect(rig.own.reading == nil && !rig.own.readsShare)
        #expect(OwnReadingStore(defaults: rig.defaults).load() == nil)
        #expect(AccessStore(secrets: rig.secrets).access?.account == nil)
        rig.own.take(.init(revision: 5, account: Rig.account))
        rig.date += 7200
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 1 && !rig.own.readsShare)
    }

    /// The Keychain can outlast a deleted app; what was lent to it doesn't.
    @Test func anotherInstallStartsWithNone() {
        let rig = Rig()
        rig.relaunch()
        #expect(rig.own.readsShare, "an ordinary relaunch keeps it")
        for key in rig.defaults.dictionaryRepresentation().keys { rig.defaults.removeObject(forKey: key) }
        rig.relaunch()
        #expect(!rig.own.readsShare && AccessStore(secrets: rig.secrets).access == nil)
    }

    /// Share says LOW and HIGH with a number past each end; its error numbers are no reading.
    @Test(arguments: [(39, "LOW"), (401, "HIGH"), (40, "40"), (400, "400"), (5, nil), (0, nil), (600, nil)])
    func theEndsOfTheScale(mgdl: Int, text: String?) {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let own = OwnReading(mgdl: mgdl, trend: nil, measuredAt: at, receivedAt: at)
        #expect(own.map { GlucoseFace(OwnReading.fill(nil, with: $0, at: at), at: at).text } == text)
    }

    // MARK: The sensor

    private func until(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return await condition()
    }

    private func state(_ mgdl: Int, _ at: Date, _ status: GlucoseSourceStatus = .connected) -> GlucoseSourceState {
        GlucoseSourceState(
            latest: GlucoseSample(mgdl: mgdl, date: at, trend: .flat, sourceID: "sensor"),
            history: [
                GlucoseReading(date: at.addingTimeInterval(-300), mgdl: mgdl - 5), GlucoseReading(date: at, mgdl: mgdl)
            ], status: status)
    }

    /// It listens only once the phone allows it, from the first moment of a launch, and stops when it no longer may.
    @Test func theSensorIsReadOnlyWhileAllowed() async throws {
        let rig = Rig(login: false)
        #expect(rig.made == 0, "nothing asks for Bluetooth before it is turned on")
        rig.own.take(.init(revision: 5, account: nil, readsSensor: true))
        let first = try #require(rig.source)
        #expect(await until { await first.starts == 1 })
        await first.says(state(142, rig.date))
        #expect(await until { rig.own.reading?.glucose.value.mgdl == 142 })
        #expect(rig.own.reading?.source == .sensor && rig.own.reading?.earlier.map(\.mgdl) == [137])
        #expect(rig.own.lines.map(\.name) == ["Dexcom sensor"])
        // watchOS started the app again for its link.
        rig.relaunch()
        let second = try #require(rig.source)
        #expect(await until { await second.starts == 1 })
        #expect(rig.own.reading?.glucose.value.mgdl == 142)
        rig.own.take(.init(revision: 6, account: nil))
        #expect(await until { await second.stops == 1 })
        #expect(rig.own.reading == nil && rig.own.lines.isEmpty)
        rig.relaunch()
        #expect(rig.made == 0)
    }

    /// While the sensor brings readings Share isn't asked, and the newer of the two is shown.
    @Test func theSensorComesBeforeShare() async throws {
        let rig = Rig()
        rig.own.take(.init(revision: 6, account: Rig.account, readsSensor: true))
        let sensor = try #require(rig.source)
        #expect(await until { await sensor.starts == 1 })
        await sensor.says(state(150, rig.date.addingTimeInterval(-60)))
        #expect(await until { rig.own.reading != nil })
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 0)
        rig.date += 600
        rig.share.says(.success([rig.reading(160, 60)]))
        await rig.own.readIfDue(known: nil)
        #expect(rig.own.reading?.source == .share && rig.own.reading?.glucose.value.mgdl == 160)
        await sensor.says(state(150, rig.date.addingTimeInterval(-300)))
        await sensor.says(state(165, rig.date))
        #expect(await until { rig.own.reading?.glucose.value.mgdl == 165 })
    }

    /// Below the sensor's range is said, never left at the reading before it.
    @Test func aLowFromTheSensorIsShown() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var low = state(45, at)
        low.belowRangeAt = at.addingTimeInterval(300)
        let own = try #require(OwnReading(low))
        let now = at.addingTimeInterval(310)
        #expect(GlucoseFace(OwnReading.fill(nil, with: own, at: now), at: now).text == "LOW")
        #expect(own.earlier.map(\.mgdl) == [40, 45])
    }

    /// Without Dexcom's app on the watch a link only gets in the way of Dexcom's others: it stops, says what is missing, and
    /// tries again later when the app is opened.
    @Test func withoutDexcomsAppItStops() async throws {
        let rig = Rig(login: false)
        rig.own.take(.init(revision: 5, account: nil, readsSensor: true))
        let sensor = try #require(rig.source)
        #expect(await until { await sensor.starts == 1 })
        await sensor.says(.init(latest: nil, status: .unavailable(.dexcomAppNotConnected)))
        #expect(await until { await sensor.stops == 1 })
        #expect(rig.own.lines.first?.text.contains("Direct to Apple Watch") == true)
        rig.own.lookAgain()
        rig.date += 60
        rig.own.lookAgain()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await sensor.starts == 1)
        // watchOS starts the app anew for each update of the watch face: not a reason to try.
        rig.relaunch()
        rig.date += 1800
        rig.relaunch()
        #expect(rig.made == 0 && rig.own.lines.first?.text.contains("Direct to Apple Watch") == true)
        rig.own.lookAgain()
        let again = try #require(rig.source)
        #expect(await until { await again.starts == 1 })
    }

    /// Switched off and on at once, it ends up on.
    @Test func offAndOnEndsOn() async throws {
        let rig = Rig(login: false)
        rig.own.take(.init(revision: 5, account: nil, readsSensor: true))
        let sensor = try #require(rig.source)
        for revision in 0..<10 {
            rig.own.take(.init(revision: 6 + revision * 2, account: nil))
            rig.own.take(.init(revision: 7 + revision * 2, account: nil, readsSensor: true))
        }
        #expect(await until { await sensor.stops == 10 })
        #expect(await until { await sensor.last == "start" })
    }

    /// Switched off before it has got going, as word left by the phone can at a launch, it never starts.
    @Test func offAtOnceEndsOff() async throws {
        let rig = Rig(login: false)
        rig.own.take(.init(revision: 5, account: nil, readsSensor: true))
        let sensor = try #require(rig.source)
        rig.own.take(.init(revision: 6, account: nil))
        #expect(await until { await sensor.stops == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await sensor.last == "stop")
    }

    /// Off and on again, the sensor is still the one to look for at the next launch.
    @Test func offKeepsTheSensorItFollowed() {
        let rig = Rig(login: false)
        rig.own.take(.init(revision: 5, account: nil, readsSensor: true))
        let key = "cgm.dexcomg7.sensorName"
        rig.defaults.set("DXCM15", forKey: key)
        rig.own.take(.init(revision: 6, account: nil))
        rig.own.take(.init(revision: 7, account: nil, readsSensor: true))
        #expect(rig.defaults.string(forKey: key) == "DXCM15")
    }

    /// A closed watch app hears at once that the sensor may not be read, though its sign-in stays and isn't left with that.
    @Test func theSensorsEndReachesAClosedApp() async throws {
        let session = PhoneEndTests.Session()
        let transport = connected(session, reachable: false)
        var link = WatchLinkState()
        link.status = StatusPayload(
            sentAt: 1_800_000_000, configRevision: "", pumpLink: .connected, bolusBlock: nil, activeBolus: nil,
            alerts: [])
        transport.linkChanged(link)
        let rig = Rig(login: false)
        rig.own.take(.init(revision: 5, account: Rig.account, readsSensor: true))
        let sensor = try #require(rig.source)
        #expect(await until { await sensor.starts == 1 })
        await sensor.says(state(142, rig.date))
        #expect(await until { rig.own.reading != nil })

        let watch = PhoneEndTests.Session()
        let phone = PhoneConnection(session: watch)
        phone.onDexcomAccess = { rig.own.take($0) }
        phone.onSensorEnded = { rig.own.stopSensor(revision: $0) }
        phone.start { _ in }
        transport.dexcomAccess = .init(revision: 5, account: Rig.account, readsSensor: true)
        watch.tell(.kept(try #require(session.kept.last)))
        #expect(rig.own.reading != nil, "nothing new")
        transport.dexcomAccess = .init(revision: 6, account: Rig.account)
        let left = try #require(session.kept.last)
        // Nothing of the sign-in, by name: only that the sensor may not be read, as of when.
        #expect(left.dictionary.keys.sorted() == ["accessRevision", "status"] && left.accessRevision == 6)
        watch.tell(.kept(left))
        #expect(await until { await sensor.stops == 1 })
        #expect(rig.own.reading == nil && rig.own.readsShare)
        // All of it is still taken when it comes.
        rig.own.take(.init(revision: 6, account: nil))
        #expect(!rig.own.readsShare)
    }

    /// A launch before the watch's first unlock finds nothing to read with; opening the app looks again.
    @Test func aLaunchWhileLockedIsMadeUpFor() async throws {
        let rig = Rig(login: false)
        rig.own.take(.init(revision: 5, account: nil, readsSensor: true))
        rig.secrets.isLocked = true
        rig.relaunch()
        #expect(rig.made == 0 && rig.own.lines.isEmpty)
        rig.secrets.isLocked = false
        rig.own.lookAgain()
        let sensor = try #require(rig.source)
        #expect(await until { await sensor.starts == 1 })
    }

    /// A face showing what may no longer be kept is drawn again at once.
    @Test func theFaceIsDrawnAgainWhenTheSourceChanges() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var phone = StatusSnapshot(publishedAt: at)
        phone.glucose = Observed(PumpGlucose(mgdl: 100, trend: .flat), measuredAt: at, receivedAt: at)
        let now = at.addingTimeInterval(910)
        let own = OwnReading(mgdl: 104, trend: nil, measuredAt: now, receivedAt: now)
        let shown = try #require(OwnReading.fill(phone, with: own, at: now))
        #expect(OwnReading.isDue(shown, after: nil, now: now))
        #expect(!OwnReading.isDue(shown, after: (shown, now), now: now.addingTimeInterval(60)))
        #expect(OwnReading.isDue(phone, after: (shown, now), now: now.addingTimeInterval(60)))
    }

    /// The sensor's switch doesn't have a refused sign-in tried again.
    @Test func theSensorsSwitchLeavesARefusalAlone() async {
        let rig = Rig()
        rig.share.says(.failure(ShareError.loginError(errorCode: "AccountPasswordInvalid")))
        await rig.own.readIfDue(known: nil)
        rig.own.take(.init(revision: 6, account: Rig.account, readsSensor: true, accountRevision: 5))
        #expect(rig.own.isRefused)
        // Off in two steps: the word left for a closed app, then all of it once that is open.
        rig.own.stopSensor(revision: 7)
        rig.own.take(.init(revision: 7, account: Rig.account, accountRevision: 5))
        #expect(rig.own.isRefused)
        // Off and on with the watch app hearing only of the second.
        rig.own.take(.init(revision: 9, account: Rig.account, accountRevision: 5))
        #expect(rig.own.isRefused)
        rig.relaunch()
        #expect(rig.own.isRefused)
        rig.date += 7200
        await rig.own.readIfDue(known: nil)
        #expect(rig.share.asked == 1)
        rig.own.take(.init(revision: 10, account: Rig.account))
        #expect(!rig.own.isRefused, "saved again on the phone")
    }

    /// The chart goes on from the phone's last reading, each reading once.
    @Test func theChartGoesOnWithItsReadings() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var phone = StatusSnapshot(publishedAt: at)
        phone.glucose = Observed(PumpGlucose(mgdl: 100, trend: .flat), measuredAt: at, receivedAt: at)
        phone.recent = [.init(t: at.addingTimeInterval(-300), mgdl: 95), .init(t: at, mgdl: 100)]
        var own = try #require(
            OwnReading(
                mgdl: 120, trend: nil, measuredAt: at.addingTimeInterval(900), receivedAt: at.addingTimeInterval(900)))
        own.earlier = [
            .init(t: at.addingTimeInterval(2), mgdl: 100), .init(t: at.addingTimeInterval(300), mgdl: 105),
            .init(t: at.addingTimeInterval(600), mgdl: 112)
        ]
        let shown = OwnReading.fill(phone, with: own, at: at.addingTimeInterval(910))
        #expect(shown?.recent.map(\.mgdl) == [95, 100, 105, 112, 120])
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

    /// With nothing new coming, the last chart drawn has no reading left on it: it stays, and has no times on it.
    @Test func theLastChartIsEmpty() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var phone = StatusSnapshot(publishedAt: at)
        phone.glucose = Observed(PumpGlucose(mgdl: 100, trend: .flat), measuredAt: at, receivedAt: at)
        phone.recent = (0..<36).map { .init(t: at.addingTimeInterval(Double($0 - 35) * 300), mgdl: 100) }
        let own = OwnReading(mgdl: 110, trend: .flat, measuredAt: at.addingTimeInterval(300), receivedAt: at)
        for own in [nil, own] {
            let entries = FaceTimeline.entries(phone, own: own, now: at.addingTimeInterval(310), chart: true)
            let last = try #require(entries.last)
            let start = last.0.addingTimeInterval(-FaceTimeline.chartSeconds)
            #expect(last.1?.recent.contains { $0.t >= start } == false)
        }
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
        transport.dexcomAccess = .init(revision: 5, account: Rig.account)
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
        transport.dexcomAccess = .init(revision: 5, account: Rig.account)
        let status = StatusPayload(
            sentAt: 1_800_000_000, configRevision: "", pumpLink: .connected, bolusBlock: nil, activeBolus: nil,
            alerts: [])
        var link = WatchLinkState()
        link.status = status
        transport.linkChanged(link)
        let first = try #require(session.kept.last)
        #expect(first.accountEnded == nil && first.dictionary.keys.sorted() == ["accessRevision", "status"])
        transport.dexcomAccess = .init(revision: 6, account: nil)
        let last = try #require(session.kept.last)
        #expect(session.kept.count == 2 && last.accountEnded == 6)
        #expect(KeptMessages(last.dictionary) == last)
        // And the watch's end hands it on.
        let watch = PhoneEndTests.Session()
        let phone = PhoneConnection(session: watch)
        var heard: [DexcomAccess] = []
        phone.onDexcomAccess = { heard.append($0) }
        phone.start { _ in }
        watch.tell(.kept(last))
        #expect(heard == [.init(revision: 6, account: nil)])
        // The sensor may still be read, which is left beside it.
        transport.dexcomAccess = .init(revision: 7, account: nil, readsSensor: true)
        watch.tell(.kept(try #require(session.kept.last)))
        #expect(heard.last == .init(revision: 7, account: nil, readsSensor: true))
    }
}
