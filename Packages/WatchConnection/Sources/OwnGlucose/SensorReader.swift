import Connectivity
import Foundation
import GlucoseSources
import RemoteContent
import StatusContent
import WatchContent
import faBolusCore

extension DexcomAccess {
    func allows(_ source: OwnReading.Source) -> Bool { source == .share ? account != nil : readsSensor }
}

/// Reads a Dexcom G7 or ONE+ over the watch's own Bluetooth, with the reader the iPhone uses. It only listens, alongside
/// Dexcom's watch app: that app, set to read the sensor directly, signs in to it, and faBolus never writes to a sensor.
@MainActor
public final class SensorReader {
    public typealias MakeSource = @MainActor () -> (any GlucoseSource)?

    var onReading: (OwnReading) -> Void = { _ in }
    var onStatus: () -> Void = {}
    private(set) var status = GlucoseSourceStatus.idle
    private(set) var readAt: Date?

    private let defaults: UserDefaults
    private let make: MakeSource
    private let clock: () -> Date
    private var source: (any GlucoseSource)?
    private var updates: Task<Void, Never>?
    /// Starts and stops, one after the other in the order asked for: a stop overtaken by a start would leave it stopped.
    private var order: Task<Void, Never>?
    /// When it was given up because Dexcom's app wasn't signing in. Saved: watchOS starts this app anew many times a day.
    private var gaveUpAt: Date? {
        get { defaults.object(forKey: Self.gaveUpKey) as? Date }
        set { defaults.set(newValue, forKey: Self.gaveUpKey) }
    }
    private static let gaveUpKey = "dexcomSensorGaveUp"

    /// A sensor link nobody signs in on is one Dexcom's own apps go without for a moment, so without its watch app faBolus soon
    /// stops asking, and tries again only this long after.
    static let retrySeconds: TimeInterval = 30 * 60

    public init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init, make: MakeSource? = nil) {
        let settings = GlucoseSourceSettings(defaults: defaults)
        self.defaults = defaults
        self.clock = clock
        // The one with a restore identifier: watchOS starts the app again for its link.
        self.make =
            make ?? { GlucoseSourceRegistry(settings: settings).descriptor(id: GlucoseSourceRegistry.g7ID)?.make(true) }
    }

    /// Does nothing while it is running, or soon after it was given up.
    /// - Parameter asked: the user turned it on just now, or opened the app: only then is it tried again after giving up.
    func start(asked: Bool = false) {
        guard updates == nil else { return }
        if let gaveUpAt {
            guard asked, abs(clock().timeIntervalSince(gaveUpAt)) >= Self.retrySeconds else {
                status = .unavailable(.dexcomAppNotConnected)
                return
            }
            self.gaveUpAt = nil
        }
        // Kept once made: a second central can't have the same restore identifier.
        source = source ?? make()
        guard let source else { return }
        updates = Task { [weak self] in
            let states = await source.updates()
            // Turned off meanwhile: that stop has nothing to undo, and a start after it would never be stopped.
            guard !Task.isCancelled else { return }
            await self?.inOrder { await source.start() }.value
            for await state in states {
                guard let self, !Task.isCancelled else { return }
                self.take(state)
            }
        }
    }

    private func stop() {
        updates?.cancel()
        updates = nil
        if let source { inOrder { await source.stop() } }
    }

    @discardableResult private func inOrder(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let next = Task { [order] in
            await order?.value
            await work()
        }
        order = next
        return next
    }

    /// The user turned it off. The sensor it followed stays saved: the source, kept, still follows it and wouldn't save it
    /// again. It finds a new one by itself.
    func forget() {
        guard updates != nil || gaveUpAt != nil else { return }
        stop()
        gaveUpAt = nil
        status = .idle
        readAt = nil
    }

    private func take(_ state: GlucoseSourceState) {
        let changed = state.status != status
        status = state.status
        if let reading = OwnReading(state) {
            readAt = reading.glucose.agedFrom
            onReading(reading)
        }
        if status == .unavailable(.dexcomAppNotConnected) {
            gaveUpAt = clock()
            stop()
        }
        if changed { onStatus() }
    }

    func text(at now: Date) -> String {
        switch status {
        case .connected, .stale: return readAt.map { "Last read \(ValueText.age($0, now)) ago" } ?? "Connected"
        case .idle, .searching, .needsSetup:
            return readAt.map { "Last read \(ValueText.age($0, now)) ago" } ?? "Looking. Keep the app open"
        case .unavailable(.dexcomAppNotConnected): return "Turn on Direct to Apple Watch in Dexcom’s app"
        case .unavailable(.bluetoothNotAllowed): return "Allow Bluetooth in the watch’s Settings"
        case .unavailable(.sensorNotFound): return "Sensor not found"
        case .unavailable(let problem): return problem.message
        }
    }
}

extension OwnReading {
    /// The newest there is, a LOW included, with the history before it.
    init?(_ state: GlucoseSourceState) {
        let earlier = state.history.map { StatusSnapshot.Point(t: $0.date, mgdl: $0.mgdl) }
        if let low = state.belowRangeAt, low > (state.latest?.agedFrom ?? .distantPast) {
            self.init(
                mgdl: GlucosePlausibility.minimum - 1, trend: nil, measuredAt: low, receivedAt: low, source: .sensor)
        } else if let latest = state.latest {
            self.init(
                mgdl: latest.mgdl, trend: latest.trend, measuredAt: latest.date,
                receivedAt: latest.receivedAt ?? latest.date, source: .sensor)
        } else {
            return nil
        }
        let newest = glucose.agedFrom
        self.earlier = Array(
            earlier.filter { newest.timeIntervalSince($0.t) >= PumpState.sameReadingSlack }.suffix(Self.chartCount))
    }
}
