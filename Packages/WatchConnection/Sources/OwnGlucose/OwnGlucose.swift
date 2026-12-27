import Connectivity
import Foundation
import RemoteContent
import ShareClient
import StatusContent
import WatchContent
import faBolusCore

/// The watch's own glucose for when the iPhone can't bring any: from the sensor as it comes, and from Dexcom Share, over the
/// watch's own Wi-Fi or cellular, when that is due.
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
    public typealias Fetch = @Sendable (DexcomAccess.Account) async throws -> [Value]

    /// The reading, or what there is to say about it, changed.
    public var onChange: () -> Void = {}
    public private(set) var reading: OwnReading?
    /// Dexcom refused the sign-in. It isn't tried again until the iPhone sends another: a few more would lock the account,
    /// which the Dexcom app and the phone use too.
    public private(set) var isRefused = false

    private let kept: AccessStore
    /// As kept: read from the Keychain at launch, and again while there was nothing to read.
    private var access: DexcomAccess?
    private let store: OwnReadingStore
    private let defaults: UserDefaults
    private let fetch: Fetch
    private let sensor: SensorReader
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
        kept: AccessStore = AccessStore(), store: OwnReadingStore = OwnReadingStore(),
        defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init, fetch: Fetch? = nil,
        sensor: SensorReader? = nil
    ) {
        self.kept = kept
        self.store = store
        self.defaults = defaults
        self.clock = clock
        self.fetch = fetch ?? ShareSessions().fetch
        self.sensor = sensor ?? SensorReader(defaults: defaults)
        if !defaults.bool(forKey: Self.installedKey) {
            // Lent to an earlier install, by one the phone may know nothing of now.
            kept.clear()
            defaults.set(true, forKey: Self.installedKey)
        }
        access = kept.access
        self.sensor.onReading = { [weak self] in self?.show($0) }
        self.sensor.onStatus = { [weak self] in self?.onChange() }
        reading = store.load().flatMap { access?.allows($0.source) == true ? $0 : nil }
        if access?.account != nil {
            isRefused = defaults.object(forKey: Self.refusedKey) as? Int == access?.accountRevision
        }
        // At once: watchOS starts the app in the background for the sensor, and hands its link only to an app that asks.
        if access?.readsSensor == true { self.sensor.start() }
    }

    /// The iPhone said what may be read now. Whatever was read in a way that ended goes with it.
    public func take(_ access: DexcomAccess) {
        let before = kept.access
        guard kept.take(access) else { return }
        self.access = access
        // The same account saved again on the phone is one to try again; the sensor's switch says nothing about it.
        if before?.account != access.account || before?.accountRevision != access.accountRevision {
            isRefused = false
            misses = 0
            hadNoLoginAt = nil
            defaults.removeObject(forKey: Self.refusedKey)
            defaults.removeObject(forKey: Self.notBeforeKey)
        }
        if access.readsSensor { sensor.start(asked: true) } else { sensor.forget() }
        if let source = reading?.source,
            !access.allows(source) || (source == .share && before?.account != access.account)
        {
            reading = nil
            store.save(nil)
        }
        onChange()
    }

    /// The phone left word that the sensor may not be read, with a sign-in that stays: that comes when the app is next open.
    public func stopSensor(revision: Int) {
        guard var held = kept.access, held.readsSensor, held.revision < revision else { return }
        held.readsSensor = false
        // Under its own revision, so that all of what the phone has to say is still taken when it comes.
        kept.replace(held)
        access = held
        sensor.forget()
        if reading?.source == .sensor {
            reading = nil
            store.save(nil)
        }
        onChange()
    }

    /// The app came to the front. A launch before the watch's first unlock couldn't read what it may.
    public func lookAgain() {
        if access == nil { access = kept.access }
        if access?.readsSensor == true { sensor.start(asked: true) }
    }

    /// There is an account to read with.
    public var readsShare: Bool { !isRefused && access?.account != nil }

    /// The newer reading, from wherever it came.
    private func show(_ next: OwnReading) {
        if let reading, next.glucose.agedFrom.timeIntervalSince(reading.glucose.agedFrom) < PumpState.sameReadingSlack {
            return
        }
        reading = next
        store.save(next)
        onChange()
    }

    /// What the watch reads by itself and how that goes, for its Details: a name and a few words each.
    public var lines: [(name: String, text: String)] {
        guard let access else { return [] }
        var out: [(String, String)] = []
        if access.readsSensor { out.append(("Dexcom sensor", sensor.text(at: clock()))) }
        if access.account != nil {
            let at = reading.flatMap { $0.source == .share ? $0.glucose.agedFrom : nil }
            out.append(
                (
                    "Dexcom Share",
                    isRefused
                        ? "Sign-in refused"
                        : at.map { "Last read \(ValueText.age($0, clock())) ago" } ?? "Not needed yet"
                ))
        }
        return out
    }

    /// Reads Share once, when a newer reading than the newest known should be there and the last try was long enough ago.
    /// - Parameter known: when the phone's latest reading was measured.
    public func readIfDue(known: @autoclosure () -> Date?) async {
        let now = clock()
        if let hadNoLoginAt, abs(now.timeIntervalSince(hadNoLoginAt)) < Self.shortestWait { return }
        guard !isFetching, !isRefused, waited(now) else { return }
        let newest = [known(), reading?.glucose.agedFrom].compactMap { $0 }.filter { $0 <= now }.max()
        if let newest, now.timeIntervalSince(newest) < Self.readingSeconds { return }
        if access == nil { access = kept.access }
        guard let login = access, let account = login.account else {
            hadNoLoginAt = now
            return
        }
        isFetching = true
        defer { isFetching = false }
        let result: Result<[Value], any Error>
        do { result = .success(try await fetch(account)) } catch { result = .failure(error) }
        // Taken back or changed while it was being asked.
        guard access == login else { return }
        switch result {
        case .success(let values): take(values)
        case .failure(let error): failed(error, login.accountRevision)
        }
    }

    private func take(_ values: [Value]) {
        let now = clock()
        let readings = values.compactMap {
            OwnReading(
                mgdl: $0.mgdl, trend: CgmTrend.dexcom($0.trend), measuredAt: $0.measuredAt, receivedAt: now)
        }
        .sorted { $0.glucose.agedFrom < $1.glucose.agedFrom }
        guard var newest = readings.last, reading.map({ newest.glucose.agedFrom > $0.glucose.agedFrom }) ?? true else {
            return wait()
        }
        misses = 0
        wait(Self.shortestWait)
        newest.earlier = readings.dropLast().map { .init(t: $0.glucose.agedFrom, mgdl: $0.glucose.value.mgdl) }
        show(newest)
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
    private var last: (account: DexcomAccess.Account, client: ShareClient)?

    nonisolated var fetch: OwnGlucose.Fetch { { try await self.newest($0) } }

    private func newest(_ account: DexcomAccess.Account) async throws -> [OwnGlucose.Value] {
        let client: ShareClient
        if let last, last.account == account {
            client = last.client
        } else {
            client = ShareClient(username: account.username, password: account.password, shareServer: account.server)
            last = (account, client)
        }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                // Enough for the watch face's chart.
                client.fetchLast(OwnReading.chartCount) { error, values in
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
