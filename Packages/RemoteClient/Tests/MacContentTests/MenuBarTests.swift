import Foundation
import RemoteClient
import RemoteContent
import RemoteProtocol
import Testing
import faBolusCore

@testable import MacContent

private let sent = 1_800_000_000

private func config(hide: Int? = nil) -> WatchConfig {
    WatchConfig(
        bolusEnabled: false, readOnly: false, defaultBolusMode: .carbs, unitsStepMilliunits: 50, carbStepGrams: 5,
        screenOrder: [.glance], defaultScreen: .glance, detailsOrder: [], chartHours: [3], complicationSlots: [],
        complicationLabels: false, glucoseUnit: .mgdl, glucoseStaleMinutes: 6, iobStaleMinutes: 5,
        therapyStaleMinutes: 15, pumpStatusStaleMinutes: 15, glucoseHideDelayMinutes: hide,
        glucoseIncludableMinutes: 15, plotFloorMgdl: 40, plotCeilingMgdl: 400)
}

private let payload = StatusPayload(
    sentAt: sent, configRevision: "r", pumpLink: .connected,
    glucose: Timed(GlucoseReading(mgdl: 142, trend: .rising, backup: false), at: sent),
    insulinOnBoardMilliunits: Timed(1250, at: sent), reservoirMilliunits: Timed(118_900, at: sent),
    battery: Timed(BatteryReading(percent: 80, charging: true), at: sent),
    basal: Timed(.tempRate(milliunitsPerHour: 1500, percent: 150), at: sent),
    lastBolusMilliunits: Timed(2000, at: sent - 1800),
    calculator: Timed(
        CalculatorSettings(
            carbRatioMilligramsPerUnit: 7500, correctionFactor: 40, targetMgdl: 110, maxBolusMilliunits: 25_000),
        at: sent),
    maxBasalMilliunitsPerHour: Timed(3000, at: sent), bolusBlock: .watchBolusOff)

private func facts(minutes: Int, hide: Int? = nil, _ payload: StatusPayload = payload) -> ClientFacts {
    let at = { (s: Int) in ClientTime(wall: sent + s, uptime: Double(s)) }
    return ClientFacts(status: ReceivedStatus(payload, at: at(0)), config: config(hide: hide), now: at(minutes * 60))
}

private func bar(
    _ values: [MenuBarValue], minutes: Int, hide: Int? = nil, alerts: [SeverityToken] = [], phone: Bool = true,
    bolus: MenuBarContent.Bolus? = nil, readings: [HistoryPayload.Point] = [], _ payload: StatusPayload = payload
) -> MenuBarContent {
    let f = facts(minutes: minutes, hide: hide, payload)
    return MenuBarContent(
        values, snapshot: f.snapshot(readings: readings), alerts: alerts, phoneConnected: phone, bolus: bolus,
        now: f.now.date)
}

@Suite struct MenuBarTests {
    @Test func aCurrentReadingIsColoredWithItsArrow() {
        let content = bar([.glucose, .trend], minutes: 2)
        #expect(content.text == "142 ↗")
        #expect(content.pieces.map(\.tone) == [.range(.inRange), .range(.inRange)])
        #expect(!content.phoneMissing)
    }

    /// Past the phone's window it is greyed with its age, and the arrow and the change, which say what glucose is
    /// doing now, go.
    @Test func anOldReadingNeverLooksCurrent() {
        let readings = (0..<8).map { HistoryPayload.Point(at: sent - 2100 + $0 * 300, mgdl: 100 + $0 * 6) }
        #expect(bar([.glucose, .trend, .change], minutes: 5, readings: readings).text == "142 ↗ +36 30m")
        for minutes in [7, 9, 120] {
            let content = bar([.glucose, .trend, .change], minutes: minutes, readings: readings)
            #expect(content.pieces.map(\.tone) == [.old], "\(minutes)")
            #expect(content.text.hasPrefix("142 · "))
        }
        #expect(bar([.glucose], minutes: 9).text == "142 · 9 min")
        #expect(bar([.glucose, .age], minutes: 9).text == "142 9 min", "its age once")
        #expect(bar([.glucose, .age], minutes: 9).pieces.allSatisfy { $0.tone == .old })
        #expect(bar([.glucose], minutes: 9).spoken == "Old glucose 142, 9 min ago")
    }

    @Test func pastTheHideTimeItIsGone() {
        #expect(bar([.glucose, .age], minutes: 10, hide: 5).text == "142 10 min")
        #expect(bar([.glucose, .age], minutes: 12, hide: 5).text == "--")
    }

    /// The iPhone going away marks the item and leaves the values to age by themselves.
    @Test func withoutTheIPhoneValuesAgeOn() {
        let away = bar([.glucose], minutes: 3, phone: false)
        #expect(away.phoneMissing && away.text == "142" && away.spoken.hasPrefix("iPhone not connected"))
        #expect(bar([.glucose], minutes: 20, phone: false).pieces.first?.tone == .old)
    }

    @Test func otherValuesPastTheirWindowAreDashes() {
        let values: [MenuBarValue] = [.iob, .reservoir, .battery, .basal]
        #expect(bar(values, minutes: 4).text == "1.25 U 118 U 80% 1.50 U/hr")
        #expect(bar(values, minutes: 6).text == "-- 118 U 80% 1.50 U/hr", "IOB has its own, shorter window")
        #expect(bar(values, minutes: 16).text == "-- -- -- --")
        #expect(bar([.lastBolus], minutes: 30).text == "2.00 U 1 h", "when it was given, never old")
    }

    @Test func aReadingBeyondTheSensorIsntANumber() {
        var p = payload
        p.glucose = Timed(GlucoseReading(mgdl: 40, trend: nil, backup: false, caution: .low), at: sent)
        #expect(bar([.glucose, .trend], minutes: 1, p).text == "LOW")
    }

    @Test func thereIsAlwaysSomethingToClick() {
        let nothing = MenuBarContent(
            [.alerts], snapshot: nil, phoneConnected: false, now: Date())
        #expect(nothing.text == "faBolus")
        #expect(MenuBarContent([.glucose], snapshot: nil, phoneConnected: false, now: Date()).text == "--")
        #expect(MenuBarValue.restore(nil) == [.glucose, .trend, .alerts])
        #expect(MenuBarValue.restore([]) == MenuBarValue.defaults)
        #expect(MenuBarValue.restore(["iob", "nonsense", "iob", "glucose"]) == [.iob, .glucose])
    }
}

@Suite struct MenuBarMarkTests {
    @Test func alertsTakeTheColorOfTheMostSerious() {
        #expect(bar(MenuBarValue.defaults, minutes: 1).text == "142 ↗", "nothing extra with none open")
        let some = bar(MenuBarValue.defaults, minutes: 1, alerts: [.info, .critical, .warning])
        #expect(some.text == "142 ↗ ⚠︎ 3" && some.pieces.last?.tone == .alert(.critical))
        #expect(bar([.alerts], minutes: 1, alerts: [.info, .warning]).pieces.last?.tone == .alert(.warning))
        #expect(bar([.alerts], minutes: 1, alerts: [.info]).text == "ⓘ 1")
        #expect(bar([.alerts], minutes: 1, alerts: [.critical], phone: false).pieces.last?.tone == .old)
    }

    @Test func aBolusIsMarkedWithItsDose() {
        let going = bar([.glucose], minutes: 1, bolus: .going(milliunits: 3500, isCurrent: true))
        #expect(going.mark == .bolus && going.lead?.text == "3.50 U" && going.lead?.tone == .bolus)
        #expect(going.spoken == "Bolus of 3.50 U going in, Glucose 142")
        #expect(going.text == "142", "the values stay as chosen")
        let quiet = bar([.glucose], minutes: 1, bolus: .going(milliunits: 3500, isCurrent: false))
        #expect(quiet.mark == .oldBolus && quiet.lead?.tone == .old)
        #expect(bar([.glucose], minutes: 1).mark == nil && bar([.glucose], minutes: 1).lead == nil)
    }

    /// A bolus to check outranks the missing iPhone; one that was going doesn't, as nobody knows it still is.
    @Test func theMostPressingMarkWins() {
        let check = bar([.glucose], minutes: 1, phone: false, bolus: .check("Check the pump"))
        #expect(check.bolusMarked)
        #expect(check.mark == .checkBolus && check.lead?.text == "Bolus?")
        #expect(check.spoken.hasPrefix("Check the pump, iPhone not connected"))
        let going = bar([.glucose], minutes: 1, phone: false, bolus: .going(milliunits: 3500, isCurrent: true))
        #expect(going.mark == .phoneMissing && going.lead == nil && !going.bolusMarked)
    }

    @Test func theTopAlertIsTheFirstOfTheMostSerious() {
        func alert(_ id: String, _ severity: SeverityToken) -> AlertItem {
            AlertItem(id: id, title: id, body: "", severity: severity, intent: .alert, dismissable: true)
        }
        #expect(BolusWords.topAlert([]) == nil)
        #expect(BolusWords.topAlert([alert("a", .info), alert("b", .warning), alert("c", .warning)])?.id == "b")
    }
}

@Suite struct DetailRowTests {
    private func rows(_ order: [DetailToken], minutes: Int) -> [DetailRow] {
        DetailRow.rows(order, facts: facts(minutes: minutes), alerts: 2, appVersion: "0.4.0")
    }

    @Test func eachRowIsTheWatchsWithItsOwnWindow() {
        let all = rows(DetailToken.allCases, minutes: 4)
        let text = Dictionary(uniqueKeysWithValues: all.map { ($0.token, $0.value) })
        #expect(text[.iob] == "1.25 U" && text[.reservoir] == "118 U" && text[.battery] == "80% · Charging")
        #expect(text[.carbRatio] == "7.5 g/U" && text[.isf] == "40 mg/dL/U" && text[.maxBolus] == "25.00 U")
        #expect(text[.maxBasal] == "1.50 U/hr · Temp 150% · 50% of max")
        #expect(text[.lastBolus] == "2.00 U · 34 min ago" && text[.alerts] == "2" && text[.version] == "0.4.0")
        #expect(text[.autoCorrection] == nil && text[.sensorStarted] == nil, "left out while there's none")
        #expect(all.allSatisfy { !$0.isOld })
    }

    @Test func oldRowsSaySo() {
        #expect(rows([.iob, .battery], minutes: 6).map(\.isOld) == [true, false])
        #expect(
            rows([.iob, .battery, .isf, .cgm, .lastBolus], minutes: 16).map(\.isOld) == [true, true, true, true, false])
    }

    @Test func beforeAnythingHasComeNothingIsMadeUp() {
        let empty = ClientFacts(status: nil, config: nil, now: ClientTime(wall: sent, uptime: 0))
        let rows = DetailRow.rows([.iob, .autoCorrection, .version], facts: empty, alerts: 0, appVersion: "0.4.0")
        #expect(rows.map(\.value) == ["--", "0.4.0"])
        #expect(DetailToken.restore([]).isEmpty && DetailToken.restore(nil) == DetailRow.defaults)
    }
}
