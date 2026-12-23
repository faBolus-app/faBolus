import Foundation
import RemoteClient
import RemoteProtocol
import StatusContent
import faBolusCore

/// A row of the panel's Details, as the watch's: a value past its window keeps showing, marked old, since there's
/// room here to say so.
public struct DetailRow: Sendable, Equatable, Identifiable {
    public var token: DetailToken
    public var value: String
    public var isOld: Bool
    public var id: String { token.rawValue }
    public var label: String { token.label }

    public static let defaults: [DetailToken] = [
        .iob, .reservoir, .battery, .cgm, .lastBolus, .carbRatio, .isf, .target, .maxBolus, .maxBasal
    ]

    /// The rows chosen, in order. One whose value only sometimes exists (an auto-correction, the sensor's times) is
    /// left out while there's none, as on the watch.
    public static func rows(
        _ order: [DetailToken], facts: ClientFacts, alerts: Int, appVersion: String
    ) -> [DetailRow] {
        let snapshot = facts.snapshot()
        let now = facts.now.date
        guard let status = facts.status, let snapshot else {
            return order.compactMap {
                switch $0 {
                case .alerts: return DetailRow(token: $0, value: "\(alerts)", isOld: false)
                case .version: return DetailRow(token: $0, value: appVersion, isOld: false)
                case .autoCorrection, .sensorStarted, .lastCalibration: return nil
                default: return DetailRow(token: $0, value: MenuBarContent.unknown, isOld: false)
                }
            }
        }
        let p = status.payload
        let f = snapshot.freshness
        func row<V>(_ token: DetailToken, _ value: Observed<V>?, _ window: TimeInterval, _ text: (V) -> String)
            -> DetailRow
        {
            guard let value else { return DetailRow(token: token, value: MenuBarContent.unknown, isOld: false) }
            return DetailRow(token: token, value: text(value.value), isOld: value.isStale(after: window, now: now))
        }
        func setting(_ token: DetailToken, _ text: (CalculatorSettings) -> String?) -> DetailRow {
            guard let settings = p.calculator, let shown = text(settings.value) else {
                return DetailRow(token: token, value: MenuBarContent.unknown, isOld: false)
            }
            let age = TimeInterval(status.age(settings, now: facts.now))
            return DetailRow(token: token, value: shown, isOld: age > f.therapyStaleAfter)
        }
        func event(_ token: DetailToken, _ at: Int?) -> DetailRow? {
            at.map {
                let text = MenuBarContent.age(
                    now.addingTimeInterval(-TimeInterval(status.age(of: $0, now: facts.now))), now)
                return DetailRow(token: token, value: "\(text) ago", isOld: false)
            }
        }
        return order.compactMap { token in
            switch token {
            case .iob: return row(token, snapshot.insulinOnBoard, f.insulinOnBoardStaleAfter) { formatUnits($0) }
            case .reservoir:
                return row(token, snapshot.reservoirUnits, f.pumpStatusStaleAfter) { "\(Int($0.rounded(.down))) U" }
            case .battery:
                return row(token, snapshot.battery, f.pumpStatusStaleAfter) {
                    "\($0.percent)%" + ($0.isCharging == true ? " · Charging" : "")
                }
            case .cgm:
                switch snapshot.glucosePresentation(asOf: now) {
                case .current(let g):
                    return DetailRow(token: token, value: "\(MenuBarContent.number(g)) mg/dL", isOld: false)
                case .stale(let g, _):
                    return DetailRow(token: token, value: "\(MenuBarContent.number(g)) mg/dL", isOld: true)
                case .hidden, .none: return DetailRow(token: token, value: MenuBarContent.unknown, isOld: false)
                }
            case .lastBolus:
                guard let last = snapshot.lastBolus else {
                    return DetailRow(token: token, value: MenuBarContent.unknown, isOld: false)
                }
                return DetailRow(
                    token: token, value: "\(formatUnits(last.value)) · \(MenuBarContent.age(last.agedFrom, now)) ago",
                    isOld: false)
            case .carbRatio:
                return setting(token) {
                    // Not used, and not known, with carbs off on the pump.
                    $0.carbRatioMilligramsPerUnit > 0
                        ? String(format: "%.1f g/U", Double($0.carbRatioMilligramsPerUnit) / 1000) : nil
                }
            case .isf: return setting(token) { $0.correctionFactor > 0 ? "\($0.correctionFactor) mg/dL/U" : nil }
            case .target: return setting(token) { $0.targetMgdl > 0 ? "\($0.targetMgdl) mg/dL" : nil }
            case .maxBolus: return setting(token) { formatUnits(Double($0.maxBolusMilliunits) / 1000) }
            case .maxBasal: return row(token, snapshot.basal, f.pumpStatusStaleAfter) { basal($0, p) }
            case .autoCorrection: return event(token, p.lastAutoCorrectionAt)
            case .sensorStarted: return event(token, p.cgmSession?.value.startedAt)
            case .lastCalibration: return event(token, p.cgmSession?.value.lastCalibrationAt)
            case .alerts: return DetailRow(token: token, value: "\(alerts)", isOld: false)
            case .version: return DetailRow(token: token, value: appVersion, isOld: false)
            }
        }
    }

    /// The rate, a temp rate's percent, and its share of the pump's maximum when that is known.
    private static func basal(_ state: BasalDeliveryState, _ p: StatusPayload) -> String {
        var parts = [MenuBarContent.basal(state)]
        if case .tempRate(_, let percent) = state { parts.append(percent.map { "Temp \($0)%" } ?? "Temp") }
        switch state {
        case .active(let rate), .tempRate(let rate, _):
            if let most = p.maxBasalMilliunitsPerHour?.value, most > 0 {
                parts.append("\(min(100, Int((rate * 100_000 / Double(most)).rounded())))% of max")
            }
        case .suspended, .basalIQSuspended: break
        }
        return parts.joined(separator: " · ")
    }
}

extension DetailToken {
    public var label: String {
        switch self {
        case .iob: return "Active insulin (IOB)"
        case .reservoir: return "Reservoir"
        case .battery: return "Pump battery"
        case .cgm: return "CGM"
        case .lastBolus: return "Last bolus"
        case .carbRatio: return "Carb ratio"
        case .isf: return "Correction factor (ISF)"
        case .target: return "Target glucose"
        case .maxBolus: return "Max bolus"
        case .maxBasal: return "Basal rate"
        case .autoCorrection: return "Last auto-correction"
        case .sensorStarted: return "Sensor started"
        case .lastCalibration: return "Last calibration"
        case .alerts: return "Alerts"
        case .version: return "App version"
        }
    }

    /// Stored names that are known, each once, in order. An emptied list stays empty; never chosen is the defaults.
    public static func restore(_ stored: [String]?) -> [DetailToken] {
        guard let stored else { return DetailRow.defaults }
        var out: [DetailToken] = []
        for token in stored.compactMap(DetailToken.init(rawValue:)) where !out.contains(token) { out.append(token) }
        return out
    }
}
