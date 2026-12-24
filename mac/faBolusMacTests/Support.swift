import AppKit
import MacContent
import PhonePeripheral
import RemoteClient
import RemoteProtocol
import SwiftUI
import Testing
import faBolusCore

@testable import PeerLink

/// Stands in for the link to the iPhone: takes what the app sends, and says what the phone would.
@MainActor
final class FakeLink: ClientTransport {
    private var handler: (@MainActor (ClientTransportEvent) -> Void)?
    var sent: [RemoteMessage] = []
    /// False when nothing can be handed over.
    var takes = true

    func start(_ handler: @escaping @MainActor (ClientTransportEvent) -> Void) { self.handler = handler }

    func send(_ message: WireValue, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard takes else { return false }
        if case .message(let message) = RemoteMessage.receive(message) { sent.append(message) }
        completion(true)
        return true
    }

    func connect(_ connected: Bool) { handler?(.connected(connected)) }
    func say(_ message: RemoteMessage) { handler?(.received(message.wire)) }
}

@MainActor
final class NoRequests: ClientStore {
    func loadRequest() -> Data? { nil }
    func saveRequest(_ data: Data?) {}
}

/// No Keychain: nothing paired, or the peer given.
final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: String] = [:]
    func secret(for account: String) -> String? { lock.withLock { held[account] } }
    func setSecret(_ value: String?, for account: String) throws { lock.withLock { held[account] = value } }
}

/// The app's model over a fake link, with what the phone said last. The clock is the system's, so ages are given as
/// seconds before now.
@MainActor
struct Rig {
    let model: MacModel
    let link = FakeLink()

    init(defaults: UserDefaults = Rig.defaults(), paired: Bool = false) {
        let peers = PairedPeerStore(secrets: MemorySecrets())
        if paired {
            try? peers.save(
                PairedPeer(
                    role: .mac, privateKey: Data(), peerPublicKey: Data(), sharedSecret: Data([1]),
                    peerName: "My iPhone", pairedAt: Date()))
        }
        model = MacModel(
            settings: MacSettings(defaults: defaults), link: PhonePeripheral(store: peers), transport: link,
            store: NoRequests())
        model.client.start()
    }

    static func defaults() -> UserDefaults {
        let name = "faBolusMacTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static var now: Int { Int(Date().timeIntervalSince1970) }

    func hear(
        mgdl: Int? = 142, trend: TrendToken = .rising, age: Int = 60, alerts: [AlertItem] = [],
        active: ActiveBolus? = nil, noPumpScreen: Bool = false, bolus: Bool = false, block: BolusBlockToken? = nil,
        offer: ExtendedBolusOffer? = nil, reviewable: Bool = false
    ) {
        let config = bolus ? Self.bolusConfig : Self.config
        link.connect(true)
        link.say(.config(config))
        let now = Self.now
        link.say(
            .status(
                StatusPayload(
                    sentAt: now, configRevision: config.revision, pumpLink: .connected,
                    glucose: mgdl.map {
                        Timed(GlucoseReading(mgdl: $0, trend: trend, backup: false), at: now - age)
                    },
                    insulinOnBoardMilliunits: Timed(1250, at: now - age),
                    reservoirMilliunits: Timed(118_900, at: now - age),
                    battery: Timed(BatteryReading(percent: 80, charging: false), at: now - age),
                    basal: Timed(.active(milliunitsPerHour: 850), at: now - age),
                    lastBolusMilliunits: Timed(2000, at: now - 1800),
                    calculator: Timed(
                        CalculatorSettings(
                            carbRatioMilligramsPerUnit: 7500, correctionFactor: 40, targetMgdl: 110,
                            maxBolusMilliunits: 25_000), at: now - age),
                    bolusBlock: bolus ? block : .watchBolusOff, activeBolus: active, alerts: alerts,
                    extendedOffer: offer,
                    unknownReviewable: reviewable, noPumpScreen: noPumpScreen)))
    }

    /// Confirms the dose once it has been up long enough to be read.
    func confirm() -> Bool {
        Thread.sleep(forTimeInterval: ArmedDose.settleSeconds + 0.05)
        return model.client.deliver()
    }

    /// The phone holds back the bolus just sent, asking about it.
    func refuse(asking: [ConfirmationToken]) {
        guard let sent = model.client.sent else { return }
        link.say(
            .bolusOutcome(
                BolusOutcomePayload(
                    requestId: sent.id, outcome: .failed, requestedMilliunits: sent.requestedMilliunits,
                    deliveredMilliunits: nil, message: "The pump is low on insulin. Bolus anyway?", confirm: asking,
                    sentAt: Self.now)))
    }

    func history(hours: Int) {
        let now = Self.now
        let points = stride(from: now - hours * 3600, through: now - 60, by: 300).map { at in
            HistoryPayload.Point(at: at, mgdl: 150 + Int(90 * sin(Double(at) / 5000)))
        }
        link.say(.history(HistoryPayload(sentAt: now, points: points)))
    }

    static let config = config(bolus: false)
    static let bolusConfig = config(bolus: true)

    private static func config(bolus: Bool) -> WatchConfig {
        WatchConfig(
            bolusEnabled: bolus, readOnly: false, defaultBolusMode: .carbs, unitsStepMilliunits: 50, carbStepGrams: 5,
            screenOrder: [.glance], defaultScreen: .glance, detailsOrder: [], chartHours: [3], complicationSlots: [],
            complicationLabels: false, glucoseUnit: .mgdl, glucoseStaleMinutes: 6, iobStaleMinutes: 5,
            therapyStaleMinutes: 15, pumpStatusStaleMinutes: 15, glucoseHideDelayMinutes: nil,
            glucoseIncludableMinutes: 15, plotFloorMgdl: 40, plotCeilingMgdl: 400)
    }
}

/// Draws a view as its window would, light and dark. The images aren't compared: fonts and controls differ with the
/// macOS that runs the tests. They are written to MAC_SCREENS when it is set, to look at.
@MainActor
func draw<V: View>(_ view: V, _ name: String, size: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
    for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI fills lists and charts in on the run loop's next turns.
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            Issue.record("\(name) drew nothing", sourceLocation: sourceLocation)
            continue
        }
        host.cacheDisplay(in: host.bounds, to: image)
        window.close()
        #expect(image.pixelsWide >= Int(size.width), sourceLocation: sourceLocation)
        guard let folder = ProcessInfo.processInfo.environment["MAC_SCREENS"] else { continue }
        // On a plain background, since the window's own isn't part of the view.
        let flat = NSImage(size: size, flipped: false) { rect in
            (scheme == "dark" ? NSColor(white: 0.16, alpha: 1) : .white).setFill()
            rect.fill()
            return image.draw(
                in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        guard let tiff = flat.tiffRepresentation,
            let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { continue }
        try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(scheme).png"))
    }
}
