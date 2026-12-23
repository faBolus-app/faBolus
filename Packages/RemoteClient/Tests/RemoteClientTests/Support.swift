import Foundation
import RemoteProtocol
import Testing

@testable import RemoteClient

let start = 1_800_000_000

func time(_ seconds: Int, uptime: Double? = nil) -> ClientTime {
    ClientTime(wall: start + seconds, uptime: uptime ?? Double(seconds))
}

/// A config that allows bolusing, with the phone's standard windows.
func config(
    enabled: Bool = true, autoAccept: Bool = false, odd: OddCarbsToken? = nil, carbStep: Int = 5
) -> WatchConfig {
    WatchConfig(
        bolusEnabled: enabled, readOnly: false, defaultBolusMode: .carbs, unitsStepMilliunits: 50,
        carbStepGrams: carbStep, screenOrder: [.glance], defaultScreen: .glance, detailsOrder: [], chartHours: [3],
        complicationSlots: [], complicationLabels: false, glucoseUnit: .mgdl, glucoseStaleMinutes: 6,
        iobStaleMinutes: 5, therapyStaleMinutes: 15, pumpStatusStaleMinutes: 15, glucoseHideDelayMinutes: nil,
        glucoseIncludableMinutes: 15, plotFloorMgdl: 40, plotCeilingMgdl: 400, autoAcceptCorrection: autoAccept,
        oddCarbs: odd)
}

/// A status sent at `start`, its values measured `age` seconds before.
func status(
    mgdl: Int? = 150, glucoseAge: Int = 60, caution: GlucoseCautionToken? = nil, iob: Int = 0, iobAge: Int = 10,
    ratio: Int = 10_000, isf: Int = 40, target: Int = 110, maxBolus: Int = 25_000, carbsOff: Bool = false,
    limit: Int? = nil, block: BolusBlockToken? = nil, active: ActiveBolus? = nil, alerts: [AlertItem] = [],
    offer: ExtendedBolusOffer? = nil, sentAt: Int = start, noPumpScreen: Bool = false
) -> StatusPayload {
    StatusPayload(
        sentAt: sentAt, configRevision: "r", pumpLink: .connected,
        glucose: mgdl.map {
            Timed(GlucoseReading(mgdl: $0, trend: .flat, backup: false, caution: caution), at: sentAt - glucoseAge)
        },
        insulinOnBoardMilliunits: Timed(iob, at: sentAt - iobAge),
        calculator: Timed(
            CalculatorSettings(
                carbRatioMilligramsPerUnit: ratio, correctionFactor: isf, targetMgdl: target,
                maxBolusMilliunits: maxBolus, carbsOff: carbsOff), at: sentAt - 10),
        bolusBlock: block, activeBolus: active, alerts: alerts, remoteLimitMilliunits: limit, extendedOffer: offer,
        noPumpScreen: noPumpScreen)
}

func facts(_ payload: StatusPayload, _ config: WatchConfig = config(), at seconds: Int = 0) -> ClientFacts {
    ClientFacts(status: ReceivedStatus(payload, at: time(0)), config: config, now: time(seconds))
}

/// Rows of one of the contract's fixture files.
func contractRows(_ name: String) throws -> [[String: Any]] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("RemoteProtocol/contract/\(name)")
    return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
        try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:]
    }
}

/// `#expect` for a call that changes the value it's made on, which the macro can't take apart.
func expect(_ value: Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(value, comment, sourceLocation: sourceLocation)
}
