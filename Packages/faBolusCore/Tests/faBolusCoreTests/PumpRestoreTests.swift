import Foundation
import Testing

@testable import faBolusCore

/// A backup's pump settings beside a pump's: what is said to differ, what would be written next, and what never is.
@Suite struct PumpRestoreTests {
    static let at = Date(timeIntervalSince1970: 1_800_000_000)

    static func observed<Value>(_ value: Value) -> Observed<Value> { Observed(value, measuredAt: at, receivedAt: at) }

    static func segment(_ start: Int, basal: Double = 0.8, ratio: Double? = 10, target: Int? = 110, factor: Int? = 40)
        -> InsulinDeliveryProfile.Segment
    {
        .init(
            startMinute: start, basalUnitsPerHour: basal, carbRatio: ratio, targetMgdl: target,
            insulinSensitivity: factor)
    }

    static func profile(
        _ name: String, id: Int = 1, slot: Int = 0, _ segments: [InsulinDeliveryProfile.Segment], duration: Int = 300,
        carbs: Bool = true
    ) -> PersonalProfile {
        PersonalProfile(
            profileID: id, slot: slot, name: name, insulinDurationMinutes: duration, carbEntryEnabled: carbs,
            segments: segments)
    }

    static func reminders(_ change: (inout PumpReminders) -> Void = { _ in }) -> PumpReminders {
        let off = PumpReminders.Reminder(enabled: false, frequency: 0, startMinute: 0, endMinute: 0, days: 0)
        var value = PumpReminders(
            lowGlucose: off, highGlucose: off, siteChange: off, mealBolus: [off, off, off, off], afterBolus: off,
            lowGlucoseMgdl: 80, highGlucoseMgdl: 200, siteChangeDays: 3)
        change(&value)
        return value
    }

    /// A Mobi with every setting read.
    static func mobi(_ change: (inout PumpState) -> Void = { _ in }) -> PumpState {
        var state = PumpState()
        state.model = .mobi
        state.apiVersion = observed(PumpAPIVersion(major: 3, minor: 8))
        state.personalProfiles = observed([profile("Weekday", [segment(0), segment(360, basal: 1)])])
        state.maxBolusUnits = observed(10)
        state.maxBasalUnitsPerHour = observed(3)
        state.controlIQ = observed(ControlIQStatus(isEnabled: false, activity: .normal))
        state.controlIQSettings = observed(
            ControlIQSettings(enabled: false, weight: 0, weightUnitRaw: 1, totalDailyInsulin: 0))
        let off = ControlIQSleepSchedule(enabled: false, days: 0, startMinutes: 0, endMinutes: 0)
        state.sleepSchedules = observed([off, off, off, off])
        state.pumpSettings = observed(
            PumpUserSettings(lowInsulinThresholdUnits: 20, autoOffEnabled: false, autoOffHours: 12))
        state.cgmGlucoseAlerts = observed(
            PumpCGMGlucoseAlerts(
                high: .init(enabled: true, thresholdMgdl: 200, repeatMinutes: 0),
                low: .init(enabled: true, thresholdMgdl: 80, repeatMinutes: 0)))
        state.cgmRateAlerts = observed(
            PumpCGMRateAlerts(
                rise: .init(enabled: false, mgdlPerMinute: 3), fall: .init(enabled: false, mgdlPerMinute: 3)))
        state.cgmOutOfRangeAlert = observed(PumpCGMOutOfRangeAlert(enabled: true, minutes: 20))
        state.reminders = observed(reminders())
        state.alertSnooze = observed(PumpAlertSnooze(enabled: false, minutes: 10))
        state.pumpSounds = observed(PumpSounds(quickBolus: 0, bolus: 0, reminders: 0, alerts: 0, alarms: 0))
        state.cgmAlertSound = observed(PumpCGMSound.normal)
        state.quickBolus = observed(
            QuickBolusSettings(
                enabled: false, increment: .units, unitsIncrementMilliunits: 500, carbsIncrementMilligrams: 2000))
        change(&state)
        return state
    }

    private func compare(_ saved: PumpState, with now: PumpState) -> PumpRestore {
        PumpRestore(backup: PumpSettingsBackup(saved), pump: now)
    }

    @Test func theSamePumpHasNothingToRestore() {
        let restore = compare(Self.mobi(), with: Self.mobi())
        #expect(restore.items.allSatisfy { $0.status == .same && $0.next == nil })
        #expect(restore.backup.missing.isEmpty && !restore.backup.isEmpty)
    }

    /// It survives the file: nothing is lost or added on the way.
    @Test func itComesBackAsItWasSaved() throws {
        let backup = PumpSettingsBackup(Self.mobi { $0.maxBolusUnits = Self.observed(12.5) })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(PumpSettingsBackup.self, from: encoder.encode(backup)) == backup)
    }

    @Test func whatWasNotReadIsNamed() {
        let backup = PumpSettingsBackup(
            Self.mobi {
                $0.reminders = nil
                $0.quickBolus = nil
            })
        #expect(backup.missing == ["Pump reminders", "Pump button bolus"])
        #expect(PumpRestore(backup: backup, pump: Self.mobi()).item(.reminders).status == .notInBackup)
        let unread = compare(Self.mobi(), with: Self.mobi { $0.cgmRateAlerts = nil })
        #expect(unread.item(.glucoseAlerts).status == .notRead && unread.item(.glucoseAlerts).next == nil)
        // The backup's own values still show, and none of them passes for one the pump has.
        let rows = unread.item(.glucoseAlerts).rows
        let whole = compare(Self.mobi(), with: Self.mobi()).item(.glucoseAlerts)
        #expect(!rows.isEmpty && rows.map(\.backup) == whole.rows.map(\.backup))
        #expect(rows.allSatisfy { $0.pump == nil && !$0.isSame })
        // A group no longer read after a write isn't one that settled.
        let before = compare(Self.mobi(), with: Self.mobi { $0.cgmRateAlerts = Self.observed(Self.otherRates) })
        #expect(before.item(.glucoseAlerts).next != nil)
        #expect(!before.item(.glucoseAlerts).isSettled(by: unread.item(.glucoseAlerts)))
    }

    static let otherRates = PumpCGMRateAlerts(
        rise: .init(enabled: true, mgdlPerMinute: 2), fall: .init(enabled: false, mgdlPerMinute: 3))

    /// A pump with its own screen is never written to: what differs is said to be set there.
    @Test func aTslimIsNeverWritten() {
        let now = Self.mobi {
            $0.model = .tslimX2
            $0.maxBolusUnits = Self.observed(5)
            $0.pumpSettings = Self.observed(
                PumpUserSettings(lowInsulinThresholdUnits: 30, autoOffEnabled: true, autoOffHours: 6))
            $0.reminders = nil
        }
        let restore = compare(Self.mobi(), with: now)
        #expect(restore.items.allSatisfy { $0.next == nil })
        #expect(restore.item(.limits).status == .onThePump && restore.item(.lowInsulin).status == .onThePump)
        #expect(restore.item(.reminders).status == .notRead)
    }

    @Test func aTslimsActiveProfileIsAllItHas() {
        let profile = InsulinDeliveryProfile(
            profileID: 4, name: "Home", insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [Self.segment(0)],
            wallClockOffset: 0)
        let saved = Self.mobi {
            $0.model = .tslimX2
            $0.personalProfiles = nil
            $0.profile = Self.observed(profile)
        }
        let backup = PumpSettingsBackup(saved)
        #expect(backup.profiles?.value.list.map(\.name) == ["Home"])
        #expect(backup.missing.contains("Profiles other than the active one"))
        // On another t:slim, whose other profiles aren't read, it isn't known to be missing.
        let other = compare(Self.mobi(), with: saved)
        #expect(other.item(.profile("Weekday")).status == .notRead)
    }

    // MARK: Limits and profiles need each other

    @Test func theLimitsGoTogether() {
        let restore = compare(
            Self.mobi(),
            with: Self.mobi {
                $0.maxBolusUnits = Self.observed(5)
                $0.maxBasalUnitsPerHour = Self.observed(2)
            })
        let item = restore.item(.limits)
        #expect(item.next == .limits(DeliveryLimitsChange(maxBolusUnits: 10, basalLimitMilliunits: 3000)))
        #expect(item.settles == ["Max bolus", "Basal limit"])
    }

    @Test func aMaxBolusFaBolusCannotSetIsSaidAndTheRestGoes() {
        let restore = compare(
            Self.mobi { $0.maxBolusUnits = Self.observed(12.5) },
            with: Self.mobi { $0.maxBasalUnitsPerHour = Self.observed(2) })
        let item = restore.item(.limits)
        #expect(item.next == .limits(DeliveryLimitsChange(basalLimitMilliunits: 3000)))
        #expect(item.leftOut?.contains("Max bolus") == true)
    }

    /// Raising the limit goes before the profile that needs it, lowering it after.
    @Test func theLimitAndTheProfilesWaitForEachOther() {
        let fast = [Self.profile("Weekday", [Self.segment(0, basal: 2.5)])]
        let slow = [Self.profile("Weekday", [Self.segment(0, basal: 1)])]
        let raising = compare(
            Self.mobi { $0.personalProfiles = Self.observed(fast) },
            with: Self.mobi {
                $0.personalProfiles = Self.observed(slow)
                $0.maxBasalUnitsPerHour = Self.observed(2)
            })
        guard case .blocked(let why) = raising.item(.profile("Weekday")).status else {
            Issue.record("a basal over the limit was offered")
            return
        }
        #expect(why.contains("Restore the limits first"))
        #expect(raising.item(.limits).status == .differs)
        let lowering = compare(
            Self.mobi {
                $0.personalProfiles = Self.observed(slow)
                $0.maxBasalUnitsPerHour = Self.observed(2)
            },
            with: Self.mobi { $0.personalProfiles = Self.observed(fast) })
        guard case .blocked(let why) = lowering.item(.limits).status else {
            Issue.record("a limit under a profile's basal was offered")
            return
        }
        #expect(why.contains("Restore the profiles first"))
        #expect(lowering.item(.profile("Weekday")).status == .differs)
    }

    // MARK: A profile changed in place

    /// The basal of each minute of the day.
    private func basal(_ segments: [ProfileSegmentValues]) -> [Int] {
        let sorted = segments.sorted { $0.startMinute < $1.startMinute }
        return (0..<1440).map { minute in sorted.last { $0.startMinute <= minute }?.basalMilliunits ?? -1 }
    }

    /// Carries out `write` on `profile`, as the pump does.
    private func applying(_ write: ProfileWrite, to profile: PersonalProfile) -> PersonalProfile {
        var next = profile
        func read(_ v: ProfileSegmentValues) -> InsulinDeliveryProfile.Segment {
            Self.segment(
                v.startMinute, basal: Double(v.basalMilliunits ?? 0) / 1000,
                ratio: v.carbRatioMilli.map { Double($0) / 1000 }, target: v.targetMgdl, factor: v.correctionFactor)
        }
        switch write {
        case .segment(_, _, _, .add, let values, _, _): next.segments.append(read(values))
        case .segment(_, _, let index, .modify, let values, _, _): next.segments[index] = read(values)
        case .segment(_, _, let index, .delete, _, _, _): next.segments.remove(at: index)
        case .bolusSettings(_, _, let duration, let carbs, _):
            next.insulinDurationMinutes = duration
            next.carbEntryEnabled = carbs
        default: Issue.record("\(write)")
        }
        next.segments.sort { $0.startMinute < $1.startMinute }
        return next
    }

    /// At every step each minute of the day runs its old basal or its new one, never another segment's.
    @Test func changingAProfileNeverRunsABasalFromAnotherTimeOfDay() throws {
        let old = Self.profile(
            "Weekday", [Self.segment(0, basal: 0.5), Self.segment(420, basal: 1.5), Self.segment(1200, basal: 0.9)],
            duration: 240)
        let new = Self.profile(
            "Weekday", [Self.segment(0, basal: 0.7), Self.segment(360, basal: 1.2), Self.segment(1200, basal: 1.1)])
        var now = old
        let before = basal(old.segments.map(ProfileSegmentValues.init))
        let after = basal(new.segments.map(ProfileSegmentValues.init))
        var writes = 0
        while writes < 20 {
            let state = Self.mobi { $0.personalProfiles = Self.observed([now]) }
            let item = compare(Self.mobi { $0.personalProfiles = Self.observed([new]) }, with: state).item(
                .profile("Weekday"))
            if item.status == .same { break }
            guard case .profile(let write)? = item.next else {
                Issue.record("stopped at \(item.status)")
                return
            }
            now = applying(write, to: now)
            writes += 1
            let running = basal(now.segments.map(ProfileSegmentValues.init))
            #expect((0..<1440).allSatisfy { running[$0] == before[$0] || running[$0] == after[$0] }, "\(write)")
            let next = compare(
                Self.mobi { $0.personalProfiles = Self.observed([new]) },
                with: Self.mobi { $0.personalProfiles = Self.observed([now]) }
            ).item(.profile("Weekday"))
            #expect(item.isSettled(by: next))
        }
        #expect(writes == 5)
        #expect(now.segments == new.segments && now.insulinDurationMinutes == 300)
    }

    @Test func aMissingProfileIsCreatedWholeAndLeftInactive() {
        let saved = Self.mobi {
            $0.personalProfiles = Self.observed([
                Self.profile("Weekday", [Self.segment(0), Self.segment(360, basal: 1)]),
                Self.profile("Travel", id: 2, slot: 1, [Self.segment(0, basal: 0.6), Self.segment(600)])
            ])
        }
        let item = compare(saved, with: Self.mobi()).item(.profile("Travel"))
        guard case .profile(.create(let name, let first, let duration, let carbs))? = item.next else {
            Issue.record("\(item)")
            return
        }
        #expect(name == "Travel" && first.basalMilliunits == 600 && duration == 300 && carbs)
        #expect(item.settles == ["Insulin duration", "Carbs", "From 00:00"])
    }

    /// What the profile's own screen would ask, for any segment and not only the first.
    /// A new pump may have no profile. The first one can start its basal as it's made, which is said first.
    @Test func aPumpWithNoProfileGetsThem() {
        let empty = Self.mobi {
            $0.personalProfiles = Self.observed([])
            $0.profile = nil
        }
        let restore = compare(Self.mobi(), with: empty)
        let item = restore.item(.profile("Weekday"))
        #expect(item.status == .differs && item.rows.allSatisfy { $0.pump == nil && !$0.isSame })
        guard case .profile(.create(let name, let first, _, _))? = item.next else {
            Issue.record("\(item)")
            return
        }
        #expect(name == "Weekday" && first.startMinute == 0)
        #expect(item.cautions.contains { $0.contains("no profile") && $0.contains("basal") })
        #expect(restore.item(.activeProfile).status == .blocked("Restore the profile “Weekday” first."))
        // One never read is still not known.
        #expect(
            compare(Self.mobi(), with: Self.mobi { $0.personalProfiles = nil }).item(.profile("Weekday")).status
                == .notRead)
    }

    /// The pump may not make its first profile active. The rest of it still goes, and then it can be made active.
    @Test func aFirstProfileThatIsNotActiveIsFinishedAndMadeActive() {
        let day = [Self.segment(0), Self.segment(360, basal: 1.1)]
        let saved = Self.mobi { $0.personalProfiles = Self.observed([Self.profile("Weekday", day)]) }
        func made(_ segments: [InsulinDeliveryProfile.Segment]) -> PumpState {
            Self.mobi {
                $0.personalProfiles = Self.observed([Self.profile("Weekday", slot: 1, segments)])
                $0.profile = nil
            }
        }
        let begun = compare(saved, with: made([day[0]])).item(.profile("Weekday"))
        guard case .profile(.segment(_, _, _, .add, let next, _, _))? = begun.next else {
            Issue.record("\(begun)")
            return
        }
        #expect(next.startMinute == 360)
        let whole = compare(saved, with: made(day))
        #expect(whole.item(.profile("Weekday")).status == .same)
        guard case .profile(.activate(_, let slot))? = whole.item(.activeProfile).next else {
            Issue.record("\(whole.item(.activeProfile))")
            return
        }
        #expect(slot == 1)
    }

    /// Only the active profile was read again, after it was changed: a backup has it as it is now.
    @Test func aNewerActiveProfileTakesItsPlaceAmongTheRest() {
        let later = Self.at.addingTimeInterval(86_400)
        func active(_ name: String, at date: Date = later) -> PumpSettingsBackup {
            PumpSettingsBackup(
                Self.mobi {
                    $0.personalProfiles = nil
                    $0.profile = Observed(
                        InsulinDeliveryProfile(
                            profileID: 1, name: name, insulinDurationMinutes: 300, carbEntryEnabled: true,
                            segments: [Self.segment(0, basal: 2)], wallClockOffset: 0),
                        measuredAt: date, receivedAt: date)
                })
        }
        let earlier = PumpSettingsBackup(
            Self.mobi {
                $0.personalProfiles = Self.observed([
                    Self.profile("Weekday", [Self.segment(0)]),
                    Self.profile("Weekend", id: 2, slot: 1, [Self.segment(0)])
                ])
            })
        func basal(_ backup: PumpSettingsBackup, _ name: String) -> Int? {
            backup.profiles?.value.list.first { $0.name == name }?.segments.first?.basalMilliunits
        }
        let whole = active("Weekday").filled(from: earlier)
        #expect(basal(whole, "Weekday") == 2000 && basal(whole, "Weekend") == 800)
        #expect(whole.profiles?.value.onlyActive == false && whole.profiles?.at == earlier.profiles?.at)
        // Another made active meanwhile.
        #expect(active("Weekend").filled(from: earlier).profiles?.value.active == "Weekend")
        // Renamed or new: it joins the ones kept, which may be nowhere else.
        let renamed = active("Workdays").filled(from: earlier)
        #expect(renamed.profiles?.value.active == "Workdays" && basal(renamed, "Workdays") == 2000)
        #expect(renamed.profiles?.value.list.map(\.name) == ["Weekday", "Weekend", "Workdays"])
        #expect(renamed.isWellFormed && renamed.profiles?.at == earlier.profiles?.at)
        // With no room for it, the backup has it alone and says what it lacks.
        var full = earlier
        full.profiles?.value.list = (1...PersonalProfiles.maxProfiles).map {
            PumpSettingsBackup.Profile(
                name: "P\($0)", insulinDurationMinutes: 300, carbEntryEnabled: true,
                segments: [ProfileSegmentValues(Self.segment(0))])
        }
        let alone = active("Workdays").filled(from: full)
        #expect(alone.profiles?.value.onlyActive == true && basal(alone, "Workdays") == 2000)
        #expect(alone.missing.contains("Profiles other than the active one"))
        // One read before the list was says nothing newer.
        let before = active("Weekday", at: Self.at.addingTimeInterval(-60)).filled(from: earlier)
        #expect(basal(before, "Weekday") == 800)
    }

    @Test func whatASegmentLacksIsSaidBeforeItIsWritten() {
        let night = [Self.segment(0), Self.segment(1320, basal: 0), Self.segment(1380, target: nil)]
        let saved = Self.mobi { $0.personalProfiles = Self.observed([Self.profile("Weekday", night)]) }
        for now in [
            Self.mobi(), Self.mobi { $0.personalProfiles = Self.observed([Self.profile("Other", [Self.segment(0)])]) }
        ] {
            let cautions = compare(saved, with: now).item(.profile("Weekday")).cautions
            #expect(cautions.contains("From 22:00: 0 U/hr, so no basal insulin."))
            #expect(cautions.contains("From 23:00: no target, so no correction bolus."))
        }
    }

    /// Six is the pump's most, and one there already is never deleted to make room.
    @Test func aFullPumpKeepsItsProfiles() {
        let six = (0..<6).map { Self.profile("P\($0)", id: $0, slot: $0, [Self.segment(0)]) }
        let restore = compare(Self.mobi(), with: Self.mobi { $0.personalProfiles = Self.observed(six) })
        #expect(restore.item(.profile("Weekday")).status == .blocked(ProfilesCopy.full))
        #expect(restore.otherProfiles == six.map(\.name))
    }

    @Test func aValueThePumpHasAndTheBackupDoesNotIsNotEmptied() {
        let saved = Self.mobi {
            $0.personalProfiles = Self.observed([Self.profile("Weekday", [Self.segment(0, target: nil)])])
        }
        let now = Self.mobi { $0.personalProfiles = Self.observed([Self.profile("Weekday", [Self.segment(0)])]) }
        guard case .blocked = compare(saved, with: now).item(.profile("Weekday")).status else {
            Issue.record("offered")
            return
        }
    }

    @Test func controlIQsFixedValuesAreNotWrittenOver() {
        let on = Self.observed(ControlIQStatus(isEnabled: true, activity: .normal))
        let target = Self.mobi {
            $0.personalProfiles = Self.observed([Self.profile("Weekday", [Self.segment(0, target: 120)])])
        }
        let duration = Self.mobi {
            $0.personalProfiles = Self.observed([Self.profile("Weekday", [Self.segment(0)], duration: 240)])
        }
        let now = Self.mobi {
            $0.personalProfiles = Self.observed([Self.profile("Weekday", [Self.segment(0)])])
            $0.controlIQ = on
        }
        for saved in [target, duration] {
            #expect(
                compare(saved, with: now).item(.profile("Weekday")).status == .blocked(PumpRestore.fixedByControlIQ))
        }
        let missing = Self.mobi {
            $0.controlIQ = on
            $0.personalProfiles = Self.observed([Self.profile("Other", [Self.segment(0)])])
        }
        #expect(
            compare(target, with: missing).item(.profile("Weekday")).status == .blocked(PumpRestore.fixedByControlIQ))
    }

    @Test func aProfileIsMadeActiveOnlyOnceItMatches() {
        let home = Self.profile("Home", id: 2, slot: 1, [Self.segment(0, basal: 0.6)])
        var active = home
        active.slot = 0
        let saved = Self.mobi { $0.personalProfiles = Self.observed([active]) }
        let weekday = Self.profile("Weekday", [Self.segment(0)])
        var wrong = home
        wrong.segments = [Self.segment(0, basal: 0.5)]
        let early = compare(saved, with: Self.mobi { $0.personalProfiles = Self.observed([weekday, wrong]) })
        #expect(early.item(.activeProfile).next == nil)
        let ready = compare(saved, with: Self.mobi { $0.personalProfiles = Self.observed([weekday, home]) })
        #expect(ready.item(.activeProfile).next == .profile(.activate(profileID: 2, slot: 1)))
        #expect(!ready.item(.activeProfile).cautions.isEmpty)
    }

    // MARK: Control-IQ and Sleep

    @Test func controlIQGoesOnOnlyWithACompleteProfile() {
        let saved = Self.mobi {
            $0.controlIQSettings = Self.observed(
                ControlIQSettings(enabled: true, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40))
        }
        guard case .controlIQ(let change)? = compare(saved, with: Self.mobi()).item(.controlIQ).next else {
            Issue.record("not offered")
            return
        }
        #expect(change.turnsOn && change.weightPounds == 150 && change.totalDailyInsulinUnits == 40)
        let incomplete = Self.mobi {
            $0.personalProfiles = Self.observed([Self.profile("Weekday", [Self.segment(0, target: nil)])])
        }
        #expect(compare(saved, with: incomplete).item(.controlIQ).next == nil)
    }

    @Test func turningControlIQOffSaysWhatStops() {
        let now = Self.mobi {
            $0.controlIQSettings = Self.observed(
                ControlIQSettings(enabled: true, weight: 150, weightUnitRaw: 1, totalDailyInsulin: 40))
        }
        let item = compare(Self.mobi(), with: now).item(.controlIQ)
        #expect(item.next == .controlIQ(ControlIQSettingsChange(turningOff: now.controlIQSettings!.value)))
        #expect(item.cautions.first?.contains("stops adjusting") == true && item.leftOut != nil)
    }

    /// Two schedules that swap can each only go once the other has made room.
    @Test func sleepSchedulesGoInAnOrderThatFits() {
        let night = ControlIQSleepSchedule(enabled: true, days: 0x7F, startMinutes: 1320, endMinutes: 360)
        let nap = ControlIQSleepSchedule(enabled: true, days: 0x7F, startMinutes: 780, endMinutes: 840)
        let off = ControlIQSleepSchedule(enabled: false, days: 0, startMinutes: 0, endMinutes: 0)
        let on = Self.observed(ControlIQStatus(isEnabled: true, activity: .normal))
        func pump(_ a: ControlIQSleepSchedule, _ b: ControlIQSleepSchedule, _ c: ControlIQSleepSchedule? = nil)
            -> PumpState
        {
            Self.mobi {
                $0.controlIQ = on
                $0.sleepSchedules = Self.observed([a, b, c ?? off, off])
            }
        }
        #expect(
            compare(pump(night, nap), with: pump(off, night)).item(.sleepSchedules).next == .sleepSchedule(slot: 1, nap)
        )
        guard case .blocked = compare(pump(night, nap), with: pump(nap, night)).item(.sleepSchedules).status else {
            Issue.record("an overlap was offered")
            return
        }
        // The pump's third is shown, never written.
        let third = compare(pump(off, off, nap), with: pump(off, off)).item(.sleepSchedules)
        #expect(third.next == nil && third.rows[2].isSame == false)
        let without = compare(pump(night, off), with: Self.mobi()).item(.sleepSchedules)
        #expect(without.status == .blocked(SleepScheduleCopy.closed(.controlIQOff)))
    }

    // MARK: Alerts

    @Test func eachDifferentAlertGoesInTurn() {
        let saved = Self.mobi {
            $0.cgmGlucoseAlerts = Self.observed(
                PumpCGMGlucoseAlerts(
                    high: .init(enabled: true, thresholdMgdl: 250, repeatMinutes: 60),
                    low: .init(enabled: true, thresholdMgdl: 80, repeatMinutes: 0)))
            $0.cgmOutOfRangeAlert = Self.observed(PumpCGMOutOfRangeAlert(enabled: false, minutes: 25))
        }
        let item = compare(saved, with: Self.mobi()).item(.glucoseAlerts)
        #expect(item.next == .glucoseAlert(.high, .init(enabled: true, thresholdMgdl: 250, repeatMinutes: 60)))
        #expect(item.cautions.contains { $0.contains("No sensor readings goes off") })
        let later = compare(saved, with: Self.mobi { $0.cgmGlucoseAlerts = saved.cgmGlucoseAlerts }).item(
            .glucoseAlerts)
        // Off keeps the wait the pump has.
        #expect(later.next == .outOfRangeAlert(.init(enabled: false, minutes: 20)))
    }

    /// The pump's list has 90 minutes and faBolus's doesn't: it is shown and left, and never sent as another.
    @Test func aValueFaBolusDoesNotOfferIsSaid() {
        let saved = Self.mobi {
            $0.cgmGlucoseAlerts = Self.observed(
                PumpCGMGlucoseAlerts(
                    high: .init(enabled: true, thresholdMgdl: 200, repeatMinutes: 90),
                    low: .init(enabled: true, thresholdMgdl: 80, repeatMinutes: 0)))
        }
        guard case .blocked(let why) = compare(saved, with: Self.mobi()).item(.glucoseAlerts).status else {
            Issue.record("offered")
            return
        }
        #expect(why.contains("High glucose"))
    }

    @Test func autoOffSaysWhatItDoes() {
        let saved = Self.mobi {
            $0.pumpSettings = Self.observed(
                PumpUserSettings(lowInsulinThresholdUnits: 30, autoOffEnabled: true, autoOffHours: 8))
        }
        let item = compare(saved, with: Self.mobi()).item(.lowInsulin)
        #expect(item.next == .alarms(saved.pumpSettings!.value))
        #expect(item.cautions == [PumpAlertsCopy.autoOffDetail(turningOn: true, hours: 8)])
        // An Auto-Off that is off keeps no time worth restoring.
        let unset = Self.mobi {
            $0.pumpSettings = Self.observed(
                PumpUserSettings(lowInsulinThresholdUnits: 20, autoOffEnabled: false, autoOffHours: 0))
        }
        #expect(compare(unset, with: Self.mobi()).item(.lowInsulin).status == .same)
    }

    @Test func remindersComeBackOneByOne() {
        let saved = Self.mobi {
            $0.reminders = Self.observed(
                Self.reminders {
                    $0.highGlucose = .init(enabled: true, frequency: 120, startMinute: 0, endMinute: 0, days: 0)
                    $0.mealBolus[1] = .init(enabled: true, frequency: 0, startMinute: 700, endMinute: 800, days: 0x1F)
                    $0.siteChange = .init(enabled: true, frequency: 600, startMinute: 0, endMinute: 0, days: 0)
                })
        }
        let first = compare(saved, with: Self.mobi()).item(.reminders)
        #expect(first.next == .glucoseReminder(.high, enabled: true, thresholdMgdl: 200, minutes: 120))
        #expect(first.cautions.contains { $0.contains("counts its days") })
        let second = compare(
            saved,
            with: Self.mobi {
                $0.reminders = Self.observed(Self.reminders { $0.highGlucose = saved.reminders!.value.highGlucose })
            }
        ).item(.reminders)
        #expect(second.next == .mealReminder(index: 1, enabled: true, startMinute: 700, minutes: 100, days: 0x1F))
    }

    // MARK: Reading back

    /// A write counts only when it did what was asked, and nothing that matched has moved.
    @Test func aReadBackThatDiffersIsNotSettled() {
        let saved = Self.mobi { $0.maxBolusUnits = Self.observed(12) }
        let item = compare(saved, with: Self.mobi()).item(.limits)
        #expect(item.isSettled(by: compare(saved, with: saved).item(.limits)))
        #expect(
            !item.isSettled(by: compare(saved, with: Self.mobi { $0.maxBolusUnits = Self.observed(11) }).item(.limits)))
        let moved = Self.mobi {
            $0.maxBolusUnits = Self.observed(12)
            $0.maxBasalUnitsPerHour = Self.observed(5)
        }
        #expect(!item.isSettled(by: compare(saved, with: moved).item(.limits)))
    }

    @Test func aFileWhosePartsDoNotFitIsNotWellFormed() {
        var backup = PumpSettingsBackup(Self.mobi())
        #expect(backup.isWellFormed)
        backup.profiles?.value.active = "Nobody"
        #expect(!backup.isWellFormed)
        backup = PumpSettingsBackup(Self.mobi())
        backup.profiles?.value.list[0].segments[1].startMinute = 0
        #expect(!backup.isWellFormed)
        backup = PumpSettingsBackup(Self.mobi())
        backup.reminders?.value.mealBolus.removeLast()
        #expect(!backup.isWellFormed)
    }

    @Test func whenItWasReadIsNotADifference() {
        let first = PumpSettingsBackup(Self.mobi())
        var second = first
        second.controlIQ?.at = Self.at.addingTimeInterval(60)
        #expect(first != second && first.sameSettings(as: second))
        second.maxBolusMilliunits?.value = 9000
        #expect(!first.sameSettings(as: second))
    }
}
