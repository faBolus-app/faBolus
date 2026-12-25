import Connectivity
import Foundation
import ShareClient
import WatchContent
import faBolusCore

/// Reads the newest glucose from Dexcom Share when the iPhone can't bring one, over the watch's own Wi-Fi or cellular.
@MainActor
public final class OwnGlucose {
    /// One reading as Share gives it.
    public struct Value: Sendable, Hashable {
        public var mgdl: Int
        /// Dexcom's number for the arrow.
        public var trend: Int
        public var measuredAt: Date

        public init(mgdl: Int, trend: Int, measuredAt: Date) {
            self.mgdl = mgdl
            self.trend = trend
            self.measuredAt = measuredAt
        }
    }
    /// The newest readings of an account.
    public typealias Fetch = @Sendable (GlucoseLogin.Account) async throws -> [Value]

    /// It was refused, or the reading changed.
    public var onChange: () -> Void = {}
    public private(set) var reading: OwnReading?
    /// Dexcom refused the sign-in. It isn't tried again until the iPhone sends another: a few more would lock the account,
    /// which the Dexcom app and the phone use too.
    public private(set) var isRefused = false

    private let logins: LoginStore
    private let store: OwnReadingStore
    private let defaults: UserDefaults
    private let fetch: Fetch
    private let clock: () -> Date
    private var isFetching = false
    private var misses = 0
    /// When there was last no sign-in to read with, which isn't looked for again each second.
    private var hadNoLoginAt: Date?

    private static let refusedKey = "dexcomRefusedRevision"
    private static let notBeforeKey = "dexcomNotBefore"
    /// Goes with the app when it is deleted, unlike the Keychain.
    private static let installedKey = "dexcomInstalled"

    /// A sensor has a new reading every 5 minutes, and Share gets it a little later.
    static let readingSeconds: TimeInterval = 5 * 60 + 20
    static let shortestWait: TimeInterval = 60
    static let longestWait: TimeInterval = 5 * 60
    /// How long Dexcom's lock on an account that was tried too often is left alone.
    static let lockedWait: TimeInterval = 3600

    public init(
        logins: LoginStore = LoginStore(), store: OwnReadingStore = OwnReadingStore(),
        defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init, fetch: Fetch? = nil
    ) {
        self.logins = logins
        self.store = store
        self.defaults = defaults
        self.clock = clock
        self.fetch = fetch ?? ShareSessions().fetch
        if !defaults.bool(forKey: Self.installedKey) {
            // Lent to an earlier install, by one the phone may know nothing of now.
            logins.clear()
            defaults.set(true, forKey: Self.installedKey)
        }
        let login = logins.login
        guard login?.account != nil else { return }
        reading = store.load()
        isRefused = defaults.object(forKey: Self.refusedKey) as? Int == login?.revision
    }

    /// The iPhone lent a sign-in, or took it back; without one nothing read with it stays either.
    public func take(_ login: GlucoseLogin) {
        guard logins.take(login) else { return }
        isRefused = false
        misses = 0
        hadNoLoginAt = nil
        defaults.removeObject(forKey: Self.refusedKey)
        defaults.removeObject(forKey: Self.notBeforeKey)
        reading = nil
        store.save(nil)
        onChange()
    }

    /// There is an account to read with.
    public var isOn: Bool { !isRefused && logins.login?.account != nil }

    /// Reads once, when a newer reading than the newest known should be there and the last try was long enough ago.
    /// - Parameter known: when the phone's latest reading was measured.
    public func readIfDue(known: @autoclosure () -> Date?) async {
        let now = clock()
        if let hadNoLoginAt, abs(now.timeIntervalSince(hadNoLoginAt)) < Self.shortestWait { return }
        guard !isFetching, !isRefused, waited(now) else { return }
        let newest = [known(), reading?.glucose.agedFrom].compactMap { $0 }.filter { $0 <= now }.max()
        if let newest, now.timeIntervalSince(newest) < Self.readingSeconds { return }
        guard let login = logins.login, let account = login.account else {
            hadNoLoginAt = now
            return
        }
        isFetching = true
        defer { isFetching = false }
        let result: Result<[Value], any Error>
        do { result = .success(try await fetch(account)) } catch { result = .failure(error) }
        // Taken back or changed while it was being asked.
        guard logins.login == login else { return }
        switch result {
        case .success(let values): take(values)
        case .failure(let error): failed(error, login.revision)
        }
    }

    private func take(_ values: [Value]) {
        let now = clock()
        let readings = values.compactMap {
            OwnReading(
                mgdl: $0.mgdl, trend: CgmTrend.dexcom($0.trend), measuredAt: $0.measuredAt, receivedAt: now)
        }
        guard let newest = readings.max(by: { $0.glucose.measuredAt < $1.glucose.measuredAt }),
            reading.map({ newest.glucose.measuredAt > $0.glucose.measuredAt }) ?? true
        else { return wait() }
        misses = 0
        wait(Self.shortestWait)
        reading = newest
        store.save(newest)
        onChange()
    }

    private func failed(_ error: any Error, _ revision: Int) {
        guard case .loginError(let code)? = error as? ShareError else { return wait() }
        switch code {
        case "SSO_AuthenticateAccountNotFound", "AccountPasswordInvalid", "SSO_AuthenticatePasswordInvalid":
            isRefused = true
            defaults.set(revision, forKey: Self.refusedKey)
            onChange()
        case "SSO_AuthenticateMaxAttemptsExceeed": wait(Self.lockedWait)
        default: wait()
        }
    }

    // MARK: Waiting

    /// Longer each time nothing new came, for a sensor that is off or a watch with no network.
    private func wait() {
        misses += 1
        wait(min(Self.longestWait, Self.shortestWait * pow(2, Double(misses - 1))))
    }

    /// Saved, as watchOS ends the app between two tries.
    private func wait(_ seconds: TimeInterval) {
        defaults.set(clock().addingTimeInterval(seconds).timeIntervalSince1970, forKey: Self.notBeforeKey)
    }

    private func waited(_ now: Date) -> Bool {
        let left = defaults.double(forKey: Self.notBeforeKey) - now.timeIntervalSince1970
        // A clock set back would otherwise hold it for as long as it was set back.
        return left <= 0 || left > Self.lockedWait
    }
}

/// Dexcom's client for the account last used: a new one signs in again.
private actor ShareSessions {
    private var last: (account: GlucoseLogin.Account, client: ShareClient)?

    nonisolated var fetch: OwnGlucose.Fetch { { try await self.newest($0) } }

    private func newest(_ account: GlucoseLogin.Account) async throws -> [OwnGlucose.Value] {
        let client: ShareClient
        if let last, last.account == account {
            client = last.client
        } else {
            client = ShareClient(username: account.username, password: account.password, shareServer: account.server)
            last = (account, client)
        }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                client.fetchLast(2) { error, values in
                    if let error { return continuation.resume(throwing: error) }
                    continuation.resume(
                        returning: (values ?? []).map {
                            .init(mgdl: Int($0.glucose), trend: Int($0.trend), measuredAt: $0.timestamp)
                        })
                }
            }
        } catch {
            last = nil
            throw error
        }
    }
}
