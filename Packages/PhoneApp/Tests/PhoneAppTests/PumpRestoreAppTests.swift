import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Restoring a backup's settings to a scripted pump: each group only once it is confirmed, each write through the save its
/// settings screen uses, read back before the next, and stopped at the first thing that isn't as asked.
@MainActor
@Suite struct PumpRestoreAppTests {
    /// The old pump's own settings.
    static func dress(_ pump: ScriptedPump) {
        pump.profiles = [
            ScriptedProfile(
                id: 1, name: "Weekday",
                segments: [
                    .init(startMinute: 0, basalMilliunitsPerHour: 700),
                    .init(startMinute: 360, basalMilliunitsPerHour: 1100),
                    .init(startMinute: 1200, basalMilliunitsPerHour: 800)
                ]),
            ScriptedProfile(id: 2, name: "Weekend", segments: [.init(startMinute: 0, basalMilliunitsPerHour: 650)])
        ]
        pump.maxBolusMilliunits = 12_000
        pump.maxBolusSettingMilliunits = 12_000
        pump.basalLimitMilliunits = 4000
        pump.controlIQEnabled = true
        pump.controlIQWeight = 150
        pump.controlIQTotalDailyInsulin = 45
        pump.sleepSchedules[0] = (true, 0x7F, 1380, 420)
        pump.lowInsulinAlertUnits = 30
        pump.autoOffEnabled = true
        pump.autoOffHours = 10
        pump.cgmHighAlert = (true, 240, 60)
        pump.cgmLowAlert = (true, 75, 30)
        pump.cgmRiseAlert = (true, 2)
        pump.cgmOutOfRangeAlert = (true, 45)
        pump.reminders[0] = (true, 15, 0, 0, 0)
        pump.sounds.alerts = PumpSoundOption.vibrate.rawValue
        pump.snooze = (true, 20)
        pump.quickBolusEnabled = true
        pump.quickBolusUnitsStep = 1000
    }

    static func connected(_ configure: @MainActor (ScriptedPump) -> Void = { _ in }) async -> (Phone, AppModel) {
        let phone = Phone(profile: .mobi())
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 40)
        return (phone, model)
    }

    static func backup(
        _ configure: @MainActor (ScriptedPump) -> Void = PumpRestoreAppTests.dress
    ) async throws -> BackupContents {
        let (phone, model) = await connected(configure)
        var contents: BackupContents?
        await phone.driving(model) { contents = await model.makeBackup() }
        return try #require(contents)
    }

    private func compare(_ phone: Phone, _ model: AppModel) async throws -> PumpComparison {
        var comparison: PumpComparison?
        await phone.driving(model) { comparison = await model.comparePump() }
        return try #require(comparison)
    }

    private func restore(
        _ group: PumpRestore.Group, _ shown: PumpComparison, _ phone: Phone, _ model: AppModel
    ) async throws -> (PumpRestoreEnd, PumpComparison) {
        var result: (PumpRestoreEnd, PumpComparison)?
        await phone.driving(model) { result = await model.restoreToPump(shown.restore.item(group), of: shown) }
        return try #require(result)
    }

    private func writes(_ phone: Phone) -> Int { phone.mock.pump.arrivals.filter { $0.signedTime != nil }.count }

    // MARK: The three restores

    /// New phone, same pump: once paired there is nothing to restore, and nothing is sent.
    @Test func aNewPhoneWithTheSamePumpHasNothingToRestore() async throws {
        let (phone, model) = await Self.connected(Self.dress)
        model.keepForPump(try await Self.backup())
        let before = writes(phone)
        let shown = try await compare(phone, model)
        #expect(shown.isFresh && shown.restore.items.allSatisfy { $0.status == .same })
        #expect(writes(phone) == before)
    }

    /// New pump, same phone: group by group, each confirmed, until the new pump reports all the old one had.
    @Test func aNewPumpEndsWithEverySetting() async throws {
        let (phone, model) = await Self.connected()
        let contents = try await Self.backup()
        model.keepForPump(contents)
        var shown = try await compare(phone, model)
        #expect(shown.restore.items.contains { $0.status == .differs })
        // Nothing goes by itself, however long it is left.
        let before = writes(phone)
        await phone.run(model, for: 120, step: 5)
        #expect(writes(phone) == before)

        // As the page lists them. A group that waits for another is pressed again after it.
        for _ in 0..<3 {
            for item in shown.restore.items where item.status == .differs {
                let current = shown.restore.item(item.group)
                guard current.status == .differs else { continue }
                let (end, next) = try await restore(item.group, shown, phone, model)
                #expect(end == .done(leftOut: nil), "\(item.group) \(end)")
                shown = next
            }
        }
        #expect(shown.restore.items.allSatisfy { $0.status == .same })
        let pump = phone.mock.pump
        #expect(pump.profiles.first?.name == "Weekday" && pump.profiles.map(\.name).contains("Weekend"))
        #expect(pump.basalLimitMilliunits == 4000 && pump.controlIQEnabled && pump.controlIQWeight == 150)
        #expect(pump.cgmHighAlert == (true, 240, 60) && pump.autoOffHours == 10 && pump.quickBolusUnitsStep == 1000)
    }

    /// A new pump with no profile gets them all, the first one confirmed with what it may start.
    @Test func aNewPumpWithNoProfileGetsThem() async throws {
        let (phone, model) = await Self.connected {
            $0.profiles = []
            $0.basalLimitMilliunits = 4000
        }
        model.keepForPump(try await Self.backup())
        var shown = try await compare(phone, model)
        #expect(!shown.restore.item(.profile("Weekday")).cautions.isEmpty)
        for name in ["Weekday", "Weekend"] {
            let (end, next) = try await restore(.profile(name), shown, phone, model)
            #expect(end == .done(leftOut: nil), "\(name) \(end)")
            shown = next
        }
        #expect(phone.mock.pump.profiles.map(\.name).sorted() == ["Weekday", "Weekend"])
    }

    /// Both new: the app's settings first, then the pump's settings wait through a relaunch for a pump to be paired.
    @Test func bothNewWaitsForThePumpToBePaired() async throws {
        let contents = try await Self.backup()
        let phone = Phone(profile: .mobi())
        let first = await phone.launch(paired: false)
        #expect(await first.restore(contents.app))
        first.keepForPump(contents)
        #expect(await first.comparePump() == nil)
        await first.shutdown()

        let second = await phone.launch(paired: true)
        _ = await phone.until(second) { second.pump.link == .connected }
        await phone.run(second, for: 40)
        #expect(second.waitingPumpRestore?.pump == contents.pump)
        let shown = try await compare(phone, second)
        #expect(shown.restore.item(.lowInsulin).status == .differs)
        let (end, _) = try await restore(.lowInsulin, shown, phone, second)
        #expect(end == .done(leftOut: nil) && phone.mock.pump.lowInsulinAlertUnits == 30)
        second.dropWaitingPumpRestore()
        #expect(second.waitingPumpRestore == nil)
    }

    /// Restoring the app's settings sends the pump nothing.
    @Test func theAppsSettingsNeverReachThePump() async throws {
        let (phone, model) = await Self.connected()
        let contents = try await Self.backup()
        let before = writes(phone)
        #expect(await model.restore(contents.app))
        model.keepForPump(contents)
        await phone.run(model, for: 60, step: 5)
        #expect(writes(phone) == before)
    }

    // MARK: What stops it

    @Test func aRefusedWriteStopsAndSaysWhatStayed() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        phone.mock.pump.alertWriteStatus = 1
        let (end, after) = try await restore(.glucoseAlerts, shown, phone, model)
        guard case .stopped(let why, written: 0) = end else {
            Issue.record("\(end)")
            return
        }
        #expect(why == PumpCGMAlertsCopy.notSaved)
        // One write, not one for each alert.
        #expect(phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).count == 1)
        #expect(phone.mock.pump.arrivals(of: CgmRiseFallAlertRequest.self).isEmpty)
        #expect(after.restore.item(.glucoseAlerts).status == .differs)
    }

    /// The pump says yes and keeps its own value: caught by the read back, and nothing more is sent.
    @Test func aPumpThatKeepsItsOwnValueStopsIt() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        // Its reply says taken, and the scripted pump never hears of it.
        phone.mock.pump.answers[MessageKey(CgmHighLowAlertRequest.self)] = .reply(
            CgmHighLowAlertResponse(cargo: [0]))
        let (end, _) = try await restore(.glucoseAlerts, shown, phone, model)
        #expect(end == .stopped("The pump took a change but reports something else.", written: 0))
        #expect(phone.mock.pump.arrivals(of: CgmHighLowAlertRequest.self).count == 1)
        #expect(phone.mock.pump.arrivals(of: CgmRiseFallAlertRequest.self).isEmpty)
    }

    @Test func anUnansweredWriteStopsIt() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        phone.mock.pump.answers[MessageKey(SetLowInsulinAlertRequest.self)] = .silent
        let (end, _) = try await restore(.lowInsulin, shown, phone, model)
        guard case .stopped(_, written: 0) = end else {
            Issue.record("\(end)")
            return
        }
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).count == 1)
        #expect(phone.mock.pump.arrivals(of: SetAutoOffAlertRequest.self).isEmpty)
    }

    /// What was confirmed is what is written: a pump that has changed since is shown again first.
    @Test func aPumpChangedSinceItWasShownIsShownAgain() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        phone.mock.pump.basalLimitMilliunits = 3500
        let before = writes(phone)
        let (end, now) = try await restore(.limits, shown, phone, model)
        #expect(end == .changed && writes(phone) == before)
        #expect(now.restore.item(.limits).rows.contains { $0.pump == "3.5 U/hr" })
        let (again, _) = try await restore(.limits, now, phone, model)
        #expect(again == .done(leftOut: nil) && phone.mock.pump.basalLimitMilliunits == 4000)
    }

    @Test func aBolusHoldsEverything() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        let entry = PhoneDoseEntry(id: UUID().uuidString, amount: .units(2))
        guard case .deliver(let dose) = await composed(phone, model, entry) else {
            Issue.record("the bolus wasn't composed")
            return
        }
        Task { @MainActor in _ = await model.deliver(dose) }
        _ = await phone.until(model) { model.bolusBlock != nil }
        let before = phone.mock.pump.arrivals(of: SetMaxBasalLimitRequest.self).count
        for group in [PumpRestore.Group.limits, .profile("Weekday"), .controlIQ, .lowInsulin] {
            let (end, _) = try await restore(group, shown, phone, model)
            guard case .notStarted(let why) = end else {
                Issue.record("\(group) \(end)")
                continue
            }
            #expect(why.contains("bolus"))
        }
        #expect(phone.mock.pump.arrivals(of: SetMaxBasalLimitRequest.self).count == before)
        #expect(phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).isEmpty)
    }

    private func composed(_ phone: Phone, _ model: AppModel, _ entry: PhoneDoseEntry) async -> PhoneDoseDecision? {
        var decision: PhoneDoseDecision?
        await phone.driving(model) { decision = await model.composePhoneDose(entry) }
        return decision
    }

    @Test func viewOnlyAndLeavingTheAppHoldIt() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        let before = writes(phone)
        model.settings.phoneReadOnly = true
        #expect(try await restore(.limits, shown, phone, model).0.message.contains("view only"))
        model.settings.phoneReadOnly = false
        await model.sceneChanged(active: false)
        #expect(try await restore(.limits, shown, phone, model).0.message.contains("closed or left"))
        await model.sceneChanged(active: true)
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        #expect(try await restore(.limits, shown, phone, model).0.message.contains("isn’t connected"))
        #expect(phone.mock.pump.arrivals(of: SetMaxBasalLimitRequest.self).isEmpty && writes(phone) == before)
    }

    /// The pump goes out of reach part way: it stops, says so, and what was written stays shown as the pump's.
    @Test func aLostPumpPartWayStopsIt() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        phone.mock.pump.answers[MessageKey(CgmHighLowAlertRequest.self)] = .drop(acted: true)
        let (end, _) = try await restore(.glucoseAlerts, shown, phone, model)
        guard case .stopped = end else {
            Issue.record("\(end)")
            return
        }
        #expect(phone.mock.pump.arrivals(of: CgmRiseFallAlertRequest.self).isEmpty)
        #expect(!model.restoringPump)
    }

    /// A comparison made with one pump writes nothing to another.
    @Test func anotherPumpIsNeverWrittenFromAnOldComparison() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        let other = PumpComparison(
            madeAt: shown.madeAt, restore: shown.restore, peripheralID: UUID(), model: .mobi, isFresh: true)
        let before = writes(phone)
        let (end, _) = try await restore(.limits, other, phone, model)
        #expect(end == .notStarted("Another pump is paired now.") && writes(phone) == before)
    }

    /// A t:slim is compared and never written to.
    @Test func aTslimIsComparedOnly() async throws {
        let phone = Phone()
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 40)
        model.keepForPump(try await Self.backup())
        let before = writes(phone)
        let shown = try await compare(phone, model)
        #expect(shown.restore.items.allSatisfy { $0.next == nil })
        #expect(shown.restore.items.contains { $0.status == .onThePump })
        // What faBolus can't read there is still shown, to be entered by hand.
        let alerts = shown.restore.item(.glucoseAlerts)
        #expect(alerts.status == .notRead && alerts.rows.contains { $0.backup != nil })
        #expect(phone.mock.pump.arrivals(of: RemindersRequest.self).isEmpty && writes(phone) == before)
    }

    /// A profile already there is changed in place, and one the backup doesn't have stays.
    @Test func aProfileChangesInPlace() async throws {
        let (phone, model) = await Self.connected {
            $0.basalLimitMilliunits = 4000
            $0.profiles = [
                ScriptedProfile(
                    id: 7, name: "Weekday",
                    segments: [
                        .init(startMinute: 0, basalMilliunitsPerHour: 500),
                        .init(startMinute: 420, basalMilliunitsPerHour: 900)
                    ]),
                ScriptedProfile(id: 9, name: "Clinic", segments: [.init(startMinute: 0)])
            ]
        }
        model.keepForPump(try await Self.backup())
        let shown = try await compare(phone, model)
        #expect(shown.restore.otherProfiles == ["Clinic"])
        let (end, now) = try await restore(.profile("Weekday"), shown, phone, model)
        #expect(end == .done(leftOut: nil) && now.restore.item(.profile("Weekday")).status == .same)
        let weekday = try #require(phone.mock.pump.profiles.first { $0.id == 7 })
        #expect(weekday.segments.map(\.startMinute) == [0, 360, 1200])
        #expect(phone.mock.pump.profiles.contains { $0.name == "Clinic" })
        #expect(phone.mock.pump.arrivals(of: CreateIDPRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
    }

    @Test func deletingDataDeletesWhatWasKept() async throws {
        let (phone, model) = await Self.connected()
        model.keepForPump(try await Self.backup())
        let file = phone.directory.appendingPathComponent(AppModel.backupKeepingName)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Weekend"))
        var result: AppModel.EraseResult?
        await phone.driving(model) { result = await model.fullReset(chargingPadWarned: true) }
        #expect(result == .erased && model.waitingPumpRestore == nil)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("Weekend"))
    }
}
