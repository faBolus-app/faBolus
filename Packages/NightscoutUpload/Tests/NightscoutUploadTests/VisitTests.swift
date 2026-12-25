import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// What a clinic asks for beside the doses: the calculator's numbers, alarms, fills, clock changes and settings.
@Suite struct VisitTests {
    private let had = BolusCalculation(
        glucose: 182, insulinOnBoard: 1.25, carbRatio: 9, correctionFactor: 45, targetMgdl: 110,
        foodUnits: Double(Float(3.35)), correctionUnits: -0.2, totalUnits: 3.15, overridden: true,
        correctionDeclined: false)

    private func bolus(
        _ sequence: UInt32, at minute: Double = 0, id: Int = 7, automatic: Bool? = false, extended: Bool? = nil
    ) -> PumpBolus {
        PumpBolus(
            date: minutes(minute), units: 3, bolusId: id,
            detail: BolusDetail(
                bolusId: id, automatic: automatic, carbGrams: 30, extended: extended, calculation: had),
            record: record(sequence))
    }

    private func notice(
        _ kind: PumpNotice.Kind = .alarm, _ number: Int = 2, raised: Bool, at minute: Double, _ sequence: UInt32
    ) -> PumpNotice {
        PumpNotice(
            date: minutes(minute), kind: kind, number: number, name: number == 2 ? "Occlusion" : nil,
            step: raised ? .raised : .cleared,
            record: record(sequence))
    }

    private func notices(_ notices: [PumpNotice], _ coverage: UploadBuilder.Coverage?) -> [NightscoutTreatment] {
        builder().items(PumpRecords(notices: notices), coverage: coverage).compactMap(\.treatment)
    }

    // MARK: The calculator

    @Test func aBolusCarriesWhatTheCalculatorHadAndCountsNothingTwice() throws {
        let sent = try object(try #require(builder().items(PumpRecords(boluses: [bolus(1)]), coverage: nil).first).body)
        #expect(sent["insulin"] as? Double == 3 && sent["carbs"] == nil && sent["glucose"] == nil)
        let calculator = try #require(sent["calculator"] as? [String: Any])
        #expect(calculator["glucose"] as? Int == 182 && calculator["carbs"] as? Double == 30)
        #expect(calculator["insulinOnBoard"] as? Double == 1.25 && calculator["carbRatio"] as? Double == 9)
        #expect(calculator["correctionFactor"] as? Int == 45 && calculator["target"] as? Int == 110)
        #expect(calculator["foodUnits"] as? Double == 3.35 && calculator["correctionUnits"] as? Double == -0.2)
        #expect(calculator["totalUnits"] as? Double == 3.15 && calculator["overridden"] as? Bool == true)
        #expect(calculator["correctionDeclined"] as? Bool == false)
    }

    /// As a real pump logged a phone's: no ratios, 0 for active insulin, and "changed" for an amount typed in units.
    @Test func aPhonesBolusSaysOnlyWhatItsRecordCan() throws {
        func sent(_ had: BolusCalculation) throws -> [String: Any] {
            let detail = BolusDetail(bolusId: 7, automatic: false, carbGrams: 0, calculation: had)
            let bolus = PumpBolus(date: t0, units: 1, bolusId: 7, detail: detail, record: record(1))
            let body = try #require(builder().items(PumpRecords(boluses: [bolus]), coverage: nil).first).body
            return try #require(try object(body)["calculator"] as? [String: Any])
        }
        var had = BolusCalculation(
            insulinOnBoard: 0, foodUnits: 0, correctionUnits: 0, totalUnits: 1, overridden: true,
            correctionDeclined: false, fromPhone: true)
        #expect(Set(try sent(had).keys) == ["bolus", "carbs", "totalUnits", "fromPhone"])
        had.insulinOnBoard = 1.4
        had.foodUnits = 1
        let split = try sent(had)
        #expect(split["insulinOnBoard"] as? Double == 1.4 && split["foodUnits"] as? Double == 1)
        #expect(split["correctionUnits"] as? Double == 0 && split["overridden"] == nil)
        had.fromPhone = false
        had.insulinOnBoard = 0
        #expect(try sent(had)["insulinOnBoard"] as? Double == 0 && sent(had)["overridden"] as? Bool == true)
    }

    /// The pump was told a changed dose is all food. What faBolus suggested stands in; the total is what was asked for.
    @Test func aBolusFaBolusSizedHasItsRatios() throws {
        let said = BolusCalculation(
            glucose: 182, insulinOnBoard: 1.25, foodUnits: 4, correctionUnits: 0, totalUnits: 4, overridden: false,
            correctionDeclined: false, fromPhone: true)
        var used = had
        used.totalUnits = nil
        used.pump = pumpA
        func sent(_ said: BolusCalculation) -> NightscoutTreatment.Calculator? {
            let detail = BolusDetail(bolusId: 7, carbGrams: 30, calculation: said, phoneCalculation: used)
            let bolus = PumpBolus(date: t0, units: 4, bolusId: 7, detail: detail, record: record(1))
            return builder().items(PumpRecords(boluses: [bolus]), coverage: nil).first?.treatment?.calculator
        }
        let calculator = try #require(sent(said))
        #expect(calculator.carbRatio == 9 && calculator.correctionFactor == 45 && calculator.target == 110)
        #expect(calculator.foodUnits == 3.35 && calculator.correctionUnits == -0.2 && calculator.totalUnits == 4)
        #expect(calculator.overridden == true && calculator.fromPhone == true && calculator.carbs == 30)
        // A pump that doesn't say it came from a phone gives itself away: it names no ratio, factor or target.
        var unmarked = said
        unmarked.fromPhone = false
        #expect(sent(unmarked)?.carbRatio == 9 && sent(unmarked)?.fromPhone == true)
        // One with its own was entered on the pump, whatever its number.
        unmarked.carbRatio = 12
        #expect(sent(unmarked)?.carbRatio == 12 && sent(unmarked)?.foodUnits == 4)
        // Another pump's bolus of the same number.
        used.pump = pumpB
        #expect(sent(said)?.carbRatio == nil && sent(said)?.totalUnits == 4)
    }

    @Test func controlIQsOwnBolusHasNoCalculator() {
        let sent = builder().items(PumpRecords(boluses: [bolus(1, automatic: true)]), coverage: nil)
        #expect(sent.count == 1 && sent.first?.treatment?.calculator == nil)
    }

    /// An extended bolus completes in two parts under one number, and the first leaves the phone's history before the
    /// second, which must not change then.
    @Test func bothPartsOfAnExtendedBolusCarryTheSame() {
        let parts = [bolus(1, extended: true), bolus(9, at: 120, extended: true), bolus(12, at: 130, id: 8)]
        let all = builder().items(PumpRecords(boluses: parts), coverage: nil)
        #expect(all.map { $0.treatment?.calculator?.bolus } == [7, 7, 8])
        #expect(all[0].treatment?.calculator == all[1].treatment?.calculator)
        let later = PumpRecords(boluses: Array(parts.dropFirst()))
        #expect(builder().items(later, coverage: nil) == Array(all.dropFirst()))
    }

    @Test func itsSwitchStartsWhenTurnedOnAndGoesWithTheBoluses() {
        var choices = UploadChoices()
        choices.turnOn(.bolusesAndCarbs, from: t0)
        choices.turnOn(.calculator, from: minutes(10))
        let records = PumpRecords(boluses: [bolus(1, at: 5), bolus(2, at: 15, id: 8)])
        let sent = builder(choices).items(records, coverage: nil).compactMap(\.treatment)
        #expect(sent.map { $0.calculator != nil } == [false, true])
        choices.turnOff(.bolusesAndCarbs)
        #expect(!choices.isOn(.calculator))
        choices.turnOn(.profile, from: t0)
        choices.turnOn(.settings, from: t0)
        choices.turnOff(.profile)
        #expect(!choices.isOn(.settings))
    }

    /// Its switch off, or on again from now, the site keeps what it was sent.
    @Test func detailsOnTheSiteStayWhateverTheSwitchSays() throws {
        var choices = everything(), site = FakeSite(), ledger = SentLedger(site: "a")
        func send(_ records: PumpRecords) throws {
            let items = builder(choices).items(records, coverage: nil, sentWhole: ledger.isWhole)
            try sync(items, &ledger, &site)
        }
        func details() -> Int { site.treatments.values.count { $0["calculator"] != nil } }
        try send(PumpRecords(boluses: [bolus(1)]))
        #expect(details() == 1)
        choices.turnOff(.calculator)
        let later = [bolus(1), bolus(2, at: 5, id: 8)]
        try send(PumpRecords(boluses: later))
        #expect(site.treatments.count == 2 && details() == 1)
        choices.turnOn(.calculator, from: minutes(60))
        try send(PumpRecords(boluses: later))
        #expect(site.treatments.count == 2 && details() == 1)
    }

    // MARK: Alarms and alerts

    /// A replacement pump's log says nothing of the old one's, and neither does one that restarted.
    @Test func aClearTimeOnTheSiteStays() throws {
        var site = FakeSite(), ledger = SentLedger(site: "a")
        let records = PumpRecords(notices: [notice(raised: true, at: 10, 2), notice(raised: false, at: 25, 8)])
        let other = UploadBuilder.Coverage(pump: pumpB, ranges: [1...9], syncedAt: minutes(90))
        for coverage in [held(1...9, syncedAt: 60), other, held(40...50, syncedAt: 95), nil] {
            try sync(
                builder().items(records, coverage: coverage, sentWhole: ledger.isWhole), &ledger, &site)
            let about = try #require(site.treatments.values.first?["pumpNotice"] as? [String: Any])
            #expect(about["clearedAt"] as? String == NightscoutTime.text(minutes(25)))
        }
        #expect(site.treatments.count == 1)
    }

    @Test func anAlarmSaysWhichAndIsCompletedWhenItClears() throws {
        var site = FakeSite(), ledger = SentLedger(site: "a")
        let raised = notice(raised: true, at: 10, 2)
        func send(_ notices: [PumpNotice], upTo: UInt32) throws -> [String: Any] {
            try sync(
                builder().items(PumpRecords(notices: notices), coverage: held(1...upTo, syncedAt: 60)), &ledger, &site)
            #expect(site.treatments.count == 1)
            return try #require(site.treatments.values.first)
        }
        var there = try send([raised], upTo: 5)
        #expect(there["eventType"] as? String == "Pump Alarm" && there["notes"] as? String == "Occlusion")
        #expect(there["duration"] == nil && there["insulin"] == nil)
        var about = try #require(there["pumpNotice"] as? [String: Any])
        #expect(about["kind"] as? String == "alarm" && about["number"] as? Int == 2 && about["clearedAt"] == nil)
        there = try send([raised, notice(raised: false, at: 25, 8)], upTo: 9)
        about = try #require(there["pumpNotice"] as? [String: Any])
        #expect(about["clearedAt"] as? String == NightscoutTime.text(minutes(25)))
    }

    @Test func aClearIsOnlyForItsOwnAlarmAndNeverAcrossAGap() {
        let some = [
            notice(raised: true, at: 1, 1), notice(.alert, 2, raised: false, at: 2, 2),
            notice(.alarm, 8, raised: false, at: 3, 3), notice(raised: false, at: 4, 20)
        ]
        let whole = notices(some, held(1...30, syncedAt: 10))
        #expect(whole.map { $0.pumpNotice?.clearedAt } == [NightscoutTime.text(minutes(4))])
        #expect(notices(some, held(1...5, 15...30, syncedAt: 10)).map { $0.pumpNotice?.clearedAt } == [nil])
    }

    @Test func anAnswerIsKeptWithTheTimeItAnswered() {
        func step(_ step: PumpNotice.Step, at minute: Double, _ sequence: UInt32) -> PumpNotice {
            PumpNotice(
                date: minutes(minute), kind: .alert, number: 0, name: "Low insulin", step: step,
                record: record(sequence))
        }
        let sent = notices(
            [
                step(.raised, at: 1, 1), step(.acknowledged, at: 2, 2), step(.raised, at: 30, 3),
                step(.acknowledged, at: 31, 4), step(.raised, at: 60, 5), step(.cleared, at: 70, 6)
            ], held(1...9, syncedAt: 80))
        #expect(
            sent.map { $0.pumpNotice?.acknowledgedAt }
                == [minutes(2), minutes(31), nil].map { $0.map(NightscoutTime.text) })
        // An answer is no clear.
        #expect(Set(sent.map { $0.pumpNotice?.clearedAt }) == [NightscoutTime.text(minutes(70))])
    }

    /// The glucose alerts have a switch of their own.
    @Test func theCGMsAlertsGoOnlyWithTheirSwitch() {
        let both = PumpRecords(notices: [
            PumpNotice(date: t0, kind: .cgmAlert, number: 2, name: "High glucose", step: .raised, record: record(1)),
            PumpNotice(date: minutes(1), kind: .alarm, number: 2, name: "Occlusion", step: .raised, record: record(2))
        ])
        func kinds(_ on: UploadChoices.Choice...) -> [String?] {
            var choices = UploadChoices()
            for choice in on { choices.turnOn(choice, from: .distantPast) }
            return builder(choices).items(both, coverage: nil).map { $0.treatment?.pumpNotice?.kind }
        }
        #expect(kinds(.notices) == ["alarm"] && kinds(.cgmAlerts) == ["cgmAlert"])
        #expect(kinds() == [])
    }

    @Test func aReminderSaysWhenItWasPutOffAndDismissed() throws {
        func step(_ step: PumpNotice.Step, at minute: Double, _ sequence: UInt32) -> PumpNotice {
            PumpNotice(
                date: minutes(minute), kind: .reminder, number: 2, name: "Site change reminder", step: step,
                record: record(sequence))
        }
        let sent = notices(
            [
                step(.raised, at: 1, 1), step(.snoozed, at: 2, 2), step(.raised, at: 17, 3),
                step(.acknowledged, at: 18, 4)
            ], held(1...9, syncedAt: 80))
        #expect(sent.map(\.eventType) == [.reminder, .reminder])
        #expect(sent.map(\.notes) == ["Site change reminder", "Site change reminder"])
        #expect(sent.map { $0.pumpNotice?.snoozedAt } == [NightscoutTime.text(minutes(2)), nil])
        #expect(sent.map { $0.pumpNotice?.acknowledgedAt } == [nil, NightscoutTime.text(minutes(18))])
        #expect(sent.allSatisfy { $0.pumpNotice?.clearedAt == nil })
    }

    /// The two parts of an extended bolus share its reason, and only the one cut short was stopped.
    @Test func onlyABolusThatEndedShortSaysWhy() {
        func bolus(_ units: Double, of requested: Double?, _ sequence: UInt32) -> PumpBolus {
            PumpBolus(
                date: minutes(Double(sequence)), units: units, bolusId: 7,
                detail: BolusDetail(bolusId: 7, extended: true, stopReason: .alarm), requestedUnits: requested,
                record: record(sequence))
        }
        let boluses = [bolus(2, of: 2, 1), bolus(0.5, of: 3, 2), bolus(0.5, of: nil, 3)]
        let sent = builder().items(PumpRecords(boluses: boluses), coverage: nil).compactMap(\.treatment)
        #expect(sent.map(\.stopReason) == [nil, "alarm", nil])
    }

    @Test func oneWithNoKnownNameIsNamedByItsNumber() {
        let sent = notices(
            [notice(.alert, 60, raised: true, at: 1, 1), notice(.malfunction, 9, raised: true, at: 2, 2)], nil)
        #expect(sent.map(\.eventType) == [.alert, .alarm])
        #expect(sent.map(\.notes) == ["Alert 60", "Malfunction 9"] && sent.map { $0.pumpNotice?.name } == [nil, nil])
    }

    // MARK: Fills and the clock

    @Test func aFillsUnitsAreNeverInsulin() throws {
        let changes = [EquipmentChange.Kind.tubingFilled, .cannulaFilled, .cartridgeFilled].enumerated().map {
            EquipmentChange(date: minutes(Double($0)), kind: $1, units: 12.5, record: record(UInt32($0) + 1))
        }
        let records = PumpRecords(equipmentChanges: changes)
        let sent = try builder().items(records, coverage: nil).map { try object($0.body) }
        #expect(sent.map { $0["eventType"] as? String } == ["Tubing Fill", "Site Change", "Insulin Change"])
        #expect(sent.allSatisfy { $0["filledUnits"] as? Double == 12.5 && $0["insulin"] == nil })
    }

    @Test func aClockChangeSaysHowFar() throws {
        let markers = [-3600, 0].enumerated().map {
            PumpMarker(date: minutes(Double($0)), kind: .clockSet, movedBySeconds: $1, record: record(UInt32($0) + 1))
        }
        let sent = try builder().items(PumpRecords(markers: markers), coverage: nil).map { try object($0.body) }
        #expect(sent.count == 1 && sent.first?["eventType"] as? String == "Pump Clock Change")
        #expect(sent.first?["movedBySeconds"] as? Int == -3600)
    }

    // MARK: Settings

    private func state(maxBolus: Double? = 15, controlIQ: Bool = true) -> PumpState {
        var state = PumpState()
        state.maxBolusUnits = maxBolus.map { Observed($0, measuredAt: t0, receivedAt: t0) }
        if controlIQ {
            state.controlIQSettings = Observed(
                ControlIQSettings(enabled: true, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40),
                measuredAt: t0, receivedAt: t0)
        }
        return state
    }

    private func profile(
        _ settings: NightscoutProfile.Settings?, others: [PersonalProfile]? = nil
    ) throws -> NightscoutProfile {
        let zone = try #require(TimeZone(identifier: "Etc/UTC"))
        return try NightscoutProfile(
            InsulinDeliveryProfile(
                profileID: 0, name: "Weekday", insulinDurationMinutes: 300, carbEntryEnabled: true,
                segments: [
                    .init(startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 9, targetMgdl: 110, insulinSensitivity: 45)
                ], wallClockOffset: 0), settings: settings, others: others, timeZone: zone, from: t0)
    }

    private func other(_ id: Int, _ name: String, basal: Double? = 1.1) -> PersonalProfile {
        PersonalProfile(
            profileID: id, slot: id, name: name, insulinDurationMinutes: 240, carbEntryEnabled: true,
            segments: [
                .init(startMinute: 0, basalUnitsPerHour: basal, carbRatio: 8, targetMgdl: 120, insulinSensitivity: 40)
            ])
    }

    /// The active one is named by its ID, two of one name are both kept, and one that isn't complete is left out.
    @Test func theProfilesNotInUseGoBesideTheActiveOne() throws {
        let all = [other(0, "Weekday"), other(3, "Sick"), other(4, "Weekday"), other(5, "Empty", basal: nil)]
        let sent = try object(profile(.init(state()), others: all))
        let store = try #require(sent["store"] as? [String: [String: Any]])
        #expect(sent["defaultProfile"] as? String == "Weekday")
        #expect(Set(store.keys) == ["Weekday", "Sick", "Weekday (2)"])
        func basal(_ name: String) -> Double? {
            (store[name]?["basal"] as? [[String: Any]])?.first?["value"] as? Double
        }
        #expect(basal("Weekday") == 0.8 && basal("Sick") == 1.1 && store["Sick"]?["dia"] as? Double == 4)
        let alone = try profile(.init(state()), others: [])
        #expect(try alone.fingerprint != profile(.init(state()), others: all).fingerprint)
    }

    /// They are read once a day, so after a launch they are as last sent, but for the one that has become active.
    @Test func profilesNotReadYetStayOnTheSite() throws {
        var ledger = SentLedger(site: "a")
        let sent = try profile(.init(state()), others: [other(3, "Sick"), other(4, "Travel")])
        ledger.settings = sent.settings
        ledger.settingsPump = pumpA
        ledger.others = sent.others
        #expect(try ledger.completed(profile(.init(state())), pump: pumpA)?.fingerprint == sent.fingerprint)
        #expect(try ledger.completed(profile(.init(state())), pump: pumpB)?.others == nil)
        ledger.others = try profile(nil, others: [other(3, "Sick"), other(4, "Weekday")]).others
        let now = try #require(try ledger.completed(profile(.init(state())), pump: pumpA))
        #expect(try (object(now)["store"] as? [String: Any])?.keys.sorted() == ["Sick", "Weekday"])
    }

    @Test func thePumpsOtherSettingsAreNamed() throws {
        func now<T>(_ value: T) -> Observed<T> { Observed(value, measuredAt: t0, receivedAt: t0) }
        func reminder(_ on: Bool, _ frequency: Int, _ from: Int = 0, _ to: Int = 0, _ days: Int = 0)
            -> PumpReminders.Reminder
        {
            .init(enabled: on, frequency: frequency, startMinute: from, endMinute: to, days: days)
        }
        var full = state()
        full.pumpSettings = now(PumpUserSettings(lowInsulinThresholdUnits: 20, autoOffEnabled: true, autoOffHours: 12))
        full.alertSnooze = now(PumpAlertSnooze(enabled: true, minutes: 10))
        full.sleepSchedules = now([
            ControlIQSleepSchedule(enabled: true, days: 0b110_0001, startMinutes: 1380, endMinutes: 420)
        ])
        full.reminders = now(
            PumpReminders(
                lowGlucose: reminder(true, 15), highGlucose: reminder(false, 120), siteChange: reminder(true, 1140),
                mealBolus: [reminder(true, 0, 450, 570, 0b1_1111), reminder(false, 0, 65_535, 65_535)],
                afterBolus: reminder(false, 90), lowGlucoseMgdl: 70, highGlucoseMgdl: 250, siteChangeDays: 3))
        full.pumpSounds = now(PumpSounds(quickBolus: 0, bolus: 3, reminders: 1, alerts: 2, alarms: 9))
        full.quickBolus = now(
            QuickBolusSettings(
                enabled: true, increment: .grams, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 5000))
        full.cgmGlucoseAlerts = now(
            PumpCGMGlucoseAlerts(
                high: .init(enabled: true, thresholdMgdl: 240, repeatMinutes: 60),
                low: .init(enabled: true, thresholdMgdl: 70, repeatMinutes: 0)))
        full.cgmRateAlerts = now(
            PumpCGMRateAlerts(
                rise: .init(enabled: false, mgdlPerMinute: 2), fall: .init(enabled: true, mgdlPerMinute: 3)))
        // Two of the parts are still to come, so neither whole is told yet.
        var settings = try #require(object(profile(.init(full)))["pumpSettings"] as? [String: Any])
        #expect(settings["glucoseAlerts"] == nil && settings["sounds"] == nil)
        full.cgmOutOfRangeAlert = now(PumpCGMOutOfRangeAlert(enabled: true, minutes: 20))
        full.cgmAlertSound = now(.soft)
        settings = try #require(object(profile(.init(full)))["pumpSettings"] as? [String: Any])

        #expect(settings["lowInsulin"] as? Int == 20)
        #expect((settings["autoOff"] as? [String: Any])?["hours"] as? Int == 12)
        let sleep = try #require((settings["sleepSchedules"] as? [[String: Any]])?.first)
        #expect(sleep["days"] as? [String] == ["mon", "sat", "sun"])
        #expect(sleep["from"] as? String == "23:00" && sleep["to"] as? String == "07:00")
        let reminders = try #require(settings["reminders"] as? [String: Any])
        #expect((reminders["siteChange"] as? [String: Any])?["at"] as? String == "19:00")
        let meals = try #require(reminders["mealBolus"] as? [[String: Any]])
        // One never set has no times.
        #expect(meals.map { $0["from"] as? String } == ["07:30", nil] && meals.count == 2)
        let alerts = try #require(settings["glucoseAlerts"] as? [String: Any])
        #expect((alerts["high"] as? [String: Any])?["mgdl"] as? Int == 240)
        #expect((alerts["outOfRange"] as? [String: Any])?["minutes"] as? Int == 20)
        // A sound the pump has no name for is left out.
        #expect(
            settings["sounds"] as? [String: String] == [
                "quickBolus": "beep", "bolus": "vibrate", "reminders": "mediumBeep", "alerts": "lowBeep", "cgm": "soft"
            ])
        #expect((settings["quickBolus"] as? [String: Any])?["step"] as? String == "grams")
        // As it was last sent once a launch has read nothing yet, and sent again when one of them changes.
        var ledger = SentLedger(site: "a")
        ledger.settings = .init(full)
        ledger.settingsPump = pumpA
        let sent = try profile(.init(full))
        #expect(try ledger.completed(profile(.init(PumpState())), pump: pumpA)?.fingerprint == sent.fingerprint)
        full.alertSnooze = now(PumpAlertSnooze(enabled: false, minutes: 10))
        #expect(try profile(.init(full)).fingerprint != sent.fingerprint)
    }

    @Test func aReadOfTheSettingsDoesForADay() {
        let read = SettingsRead(pump: pumpA, activeProfile: 2, at: t0)
        func isEnough(after minute: Double, pump: UInt32 = pumpA, active: Int = 2) -> Bool {
            read.isEnough(pump: pump, activeProfile: active, now: minutes(minute))
        }
        #expect(isEnough(after: 1439) && !isEnough(after: 1440) && !isEnough(after: -1))
        #expect(!isEnough(after: 5, pump: pumpB) && !isEnough(after: 5, active: 3))
    }

    @Test func settingsGoWithTheProfile() throws {
        let sent = try object(profile(.init(state())))
        let settings = try #require(sent["pumpSettings"] as? [String: Any])
        #expect(settings["maxBolus"] as? Double == 15 && settings["maxBasal"] == nil)
        let controlIQ = try #require(settings["controlIQ"] as? [String: Any])
        #expect(controlIQ["enabled"] as? Bool == true && controlIQ["weight"] as? Int == 150)
        #expect(controlIQ["weightUnits"] as? String == "lb" && controlIQ["totalDailyInsulin"] as? Int == 40)
        #expect(try object(profile(nil))["pumpSettings"] == nil)
        #expect(try profile(nil).fingerprint != profile(.init(state())).fingerprint)
    }

    /// After a launch the settings are read one by one, some of them after the profile was sent.
    @Test func aSettingNotReadYetSendsNoOtherProfile() throws {
        var ledger = SentLedger(site: "a")
        ledger.settings = .init(state())
        ledger.settingsPump = pumpA
        let sent = try profile(.init(state()))
        for unread in [state(maxBolus: nil), state(controlIQ: false), PumpState()] {
            #expect(try ledger.completed(profile(.init(unread)), pump: pumpA)?.fingerprint == sent.fingerprint)
        }
        #expect(try ledger.completed(profile(.init(state(maxBolus: 10))), pump: pumpA)?.fingerprint != sent.fingerprint)
        // Another pump's are never filled in from this one's, and nothing goes while it isn't known whose they are.
        let others = try #require(ledger.completed(profile(.init(PumpState())), pump: pumpB))
        #expect(others.settings == nil)
        #expect(try ledger.completed(profile(.init(state())), pump: nil) == nil)
        #expect(try ledger.completed(profile(nil), pump: nil) == profile(nil))
    }

    /// Nothing sent before this was kept is sent again for it.
    @Test func aLedgerFromBeforeSettingsStillReads() throws {
        let old = Data(#"{"site":"a","sent":{},"profile":"abc"}"#.utf8)
        let ledger = try JSONDecoder().decode(SentLedger.self, from: old)
        #expect(ledger.profile == "abc" && ledger.settings == nil)
    }
}
