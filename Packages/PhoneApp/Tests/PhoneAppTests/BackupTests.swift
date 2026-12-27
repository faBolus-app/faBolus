import Alerts
import CryptoKit
import Foundation
import GlucoseSources
import HueLights
import NightscoutUpload
import PumpScript
import Testing
import faBolusCore

@testable import PhoneApp

func sha256(_ data: Data) -> [UInt8] { Array(SHA256.hash(data: data)) }

/// Backing up and restoring the app's settings, by hand and by itself.
@MainActor
@Suite struct BackupTests {
    private func connected(
        _ phone: Phone, adjust: (inout AppEnvironment) -> Void = { _ in }
    ) async -> AppModel {
        let model = await phone.launch(adjust: adjust)
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 40)
        return model
    }

    private func made(_ phone: Phone, _ model: AppModel) async throws -> BackupContents {
        var contents: BackupContents?
        await phone.driving(model) { contents = await model.makeBackup() }
        return try #require(contents)
    }

    /// Every setting changed from its default, so one left out shows.
    private func changeEverything(_ settings: AppSettings) {
        settings.defaultBolusMode = .units
        settings.bolusIncrement = 0.5
        settings.carbIncrement = 10
        settings.showBolusReasoning = false
        settings.autoAcceptCorrection = true
        settings.tiaMode = true
        settings.tiaModeRounding = .up
        settings.showGlucoseUnitLabels = true
        settings.showGlucoseAxis = false
        settings.showIOBAxis = false
        settings.showBolusBars = false
        settings.showBasal = false
        settings.glucosePlotFloor = 50
        settings.glucosePlotCeiling = 350
        settings.watchPlotFloor = 50
        settings.watchPlotCeiling = 250
        settings.glucosePlotStyle = settings.glucosePlotStyle == .line ? .dots : .line
        settings.showStats = true
        settings.detailsOpen.toggle()
        settings.showPumpCGMAlertLimits = true
        settings.missedMealPrefill = true
        settings.detailsOrder = ["isf"]
        settings.pillsOrder = ["battery", "iob"]
        settings.glucoseStaleMinutes = 10
        settings.glucoseHideDelayMinutes = 30
        settings.pumpStatusStaleMinutes = 30
        settings.phoneReadOnly = true
        settings.remotesReadOnly = true
        settings.garminBolusEnabled = true
        settings.muteWatchOneWayNotice = true
        settings.remoteBolusLimitUnits = 3
        settings.watchDefaultBolusMode = .units
        settings.watchScreenOrder = ["clock", "glucose"]
        settings.watchDefaultScreen = "glucose"
        settings.watchDetailsOrder = ["iob"]
        settings.watchClockAfterBolus = true
        settings.watchClock.analog = true
        settings.watchChartRanges = [6, 24]
        settings.complicationSlots = ["basal"]
        settings.complicationNames = true
        settings.appleWatchBolusEnabled = true
        settings.appleWatchChecksWearer = true
        settings.appleWatchLayout.opensOn = "history"
        settings.liveActivityEnabled = true
        settings.liveActivityBolusEnabled = true
        settings.liveActivityLayout.style = .slim
        settings.bedtimeCheck.wakeMinutes = 500
        settings.quietFollowsFocus = false
        settings.controlIQFollowsFocus = true
        settings.pumpSoundsFollowFocus = true
    }

    /// New phone: every setting a backup keeps comes back, and still holds after a relaunch.
    @Test func everySettingComesBackOnANewPhone() async throws {
        let old = Phone(profile: .mobi())
        let first = await connected(old)
        let defaults = first.settings.backupValues()
        changeEverything(first.settings)
        let changed = first.settings.backupValues()
        // The one glucose unit there is can't be changed.
        #expect(changed.filter { defaults[$0.key] == $0.value }.keys.sorted() == ["glucoseDisplayUnit"])
        var policy = await first.alertPolicy()
        policy.pumpDisconnectDelay = .fiveMinutes
        policy.setOn(true, for: .missedMeal)
        await first.setAlertPolicy(policy)
        first.hueLights.settings.dayBrightness = 33
        // Share, as a direct one would open Bluetooth.
        await first.selectBackupSource(GlucoseSourceRegistry.shareID)
        let data = try await AppModel.backupData(try await made(old, first), passphrase: BackupFileTests.passphrase)
            .get()

        let new = Phone(profile: .mobi())
        let second = await new.launch(paired: false)
        guard case .success(let contents) = await AppModel.openBackup(data, passphrase: BackupFileTests.passphrase)
        else {
            Issue.record("didn't open")
            return
        }
        let review = await second.review(contents.app)
        #expect(!review.changesNothing && review.again == ["Pair your pump"])
        #expect(await second.restore(contents.app))
        #expect(second.settings.backupValues() == changed)
        #expect(await second.review(contents.app).changesNothing)
        #expect(await second.alertPolicy() == policy)
        #expect(second.hueLights.settings.dayBrightness == 33)
        #expect(second.chosenBackupSourceID == GlucoseSourceRegistry.shareID)
        #expect(AppSettings(defaults: new.settings).backupValues() == changed)
        // Nothing pairs, and the bolus record starts as the app makes it.
        #expect(second.pairing == nil && !second.settings.hasCompletedOnboarding)
        #expect(await second.unresolvedOutcomes().isEmpty)
    }

    /// A value the app would tidy at its next launch is saved tidied, so the backup opens.
    @Test func aSettingARelaunchWouldChangeDoesntSpoilTheBackup() async throws {
        let phone = Phone(profile: .mobi())
        let model = await phone.launch(paired: false)
        model.settings.watchScreenOrder = ["glucose"]
        model.settings.watchDefaultScreen = "clock"
        model.settings.watchPlotFloor = 60
        model.settings.watchPlotCeiling = 250
        #expect(!AppSettings.accepts(model.settings.backupValues()))
        let data = try await AppModel.backupData(try await made(phone, model), passphrase: nil).get()
        guard case .success(let contents) = await AppModel.openBackup(data, passphrase: nil) else {
            Issue.record("didn't open")
            return
        }
        #expect(contents.app.settings["garminDefaultScreen"] == .string("glucose"))
        #expect(contents.app.settings["glucosePlotFloorSmall"] == .number(50))
    }

    /// What decides who may dose is named one by one before it is restored.
    @Test func permissionsAreNamedFirst() async throws {
        let phone = Phone(profile: .mobi())
        let model = await connected(phone)
        model.settings.garminBolusEnabled = true
        model.settings.remoteBolusLimitUnits = 5
        let contents = try await made(phone, model)
        model.settings.garminBolusEnabled = false
        model.settings.remoteBolusLimitUnits = nil
        model.settings.showStats.toggle()
        let review = await model.review(contents.app)
        #expect(
            review.permissions == [
                .init(title: "Bolus from the watch", now: "Off", backup: "On"),
                .init(title: "Largest bolus from other devices", now: "No limit", backup: "5.00 U")
            ])
        #expect(review.places == ["Display and chart"] && review.again.isEmpty)
        #expect(await model.restore(contents.app))
        #expect(model.settings.garminBolusEnabled && model.settings.remoteBolusLimitUnits == 5)
    }

    /// A Mac's permission is for that pairing: another Mac in its place doesn't get it.
    @Test func onlyTheSameMacGetsItsPermissionBack() async throws {
        let phone = Phone(profile: .mobi())
        let model = await connected(phone) { $0.pairedMacs = { [0: "aaaa", 1: "bbbb"] } }
        model.settings.macsMayBolus = [0, 1]
        let contents = try await made(phone, model)
        #expect(contents.app.macsMayBolus == ["aaaa", "bbbb"])
        let other = await Phone(profile: .mobi()).launch(paired: false) { $0.pairedMacs = { [0: "cccc", 2: "bbbb"] } }
        let review = await other.review(contents.app)
        #expect(review.permissions.contains { $0.title == "Bolus from your Mac" && $0.backup == "1 Mac" })
        #expect(review.notes.contains { $0.contains("isn’t paired") })
        #expect(await other.restore(contents.app))
        #expect(other.settings.macsMayBolus == [2])
    }

    /// None of what signs in, pairs or names a device is in the file, nor anything of a dose. Each store holds a marker, and
    /// the file is searched for every one of them.
    @Test func noSecretIsEverInTheFile() async throws {
        let phone = Phone(profile: .mobi())
        let nightscout = MemorySecretStore()
        let hue = MemorySecretStore()
        let marker = "SECRETMARKER"
        let site = try NightscoutSite("https://\(marker.lowercased()).example.org")
        let token = try #require(NightscoutToken("fabolus-0123456789abcdef"))
        let model = await connected(phone) { env in
            env.nightscoutSecrets = nightscout
            env.hueSecrets = hue
            env.pairedMacs = { [0: "aaaa"] }
            let check = SiteCheck(version: "15.0.7", openToAnyone: false)
            _ = try? NightscoutStore(defaults: env.settingsDefaults, secrets: nightscout).connect(
                NightscoutConnection(site: site, check: check, connectedAt: env.clock()), token: token)
            try? HueStore(defaults: env.settingsDefaults, secrets: hue).saveBridge(
                HueBridgeConfig(
                    host: "10.9.8.7", bridgeID: marker, name: marker, certificateSHA256: Data(marker.utf8)),
                key: marker + "KEY")
        }
        try await model.saveShareAccount(username: marker + "USER", password: marker + "PASS", region: .us)
        try await model.setG6TransmitterID("8ZZ9QX")
        model.hueLights.settings.targets = [HueTarget(kind: .room, resourceID: marker, name: marker)]
        model.savePairingCode("918273")
        let contents = try await made(phone, model)
        #expect(contents.app.connections == [.pump, .mac, .hue, .nightscout, .dexcomShare, .transmitterID])
        let text = String(decoding: try BackupFile.encoder.encode(contents), as: UTF8.self)
        for secret in [
            marker, "0123456789abcdef", "8ZZ9QX", "8KX21P", "918273", "10.9.8.7", "1693", "Tandem Mobi 693",
            try #require(model.pairing).peripheralID.uuidString, String(repeating: "42", count: 8)
        ] { #expect(!text.localizedCaseInsensitiveContains(secret), "\(secret)") }
        // And no part but these: a new one has to be decided on.
        let json = try #require(
            try JSONSerialization.jsonObject(with: BackupFile.encoder.encode(contents)) as? [String: Any])
        #expect(json.keys.sorted() == ["app", "appVersion", "madeAt", "pump"])
        let app = try #require(json["app"] as? [String: Any])
        #expect(
            app.keys.sorted() == [
                "alerts", "connections", "hue", "macsMayBolus", "nightscout", "settings"
            ])
    }

    /// The pump's whole settings are read for it, and nothing is written.
    @Test func aBackupOnlyReadsThePump() async throws {
        let phone = Phone(profile: .mobi())
        let model = await connected(phone)
        let writes = phone.mock.pump.arrivals.filter { $0.signedTime != nil }.count
        let contents = try await made(phone, model)
        #expect(contents.pump?.missing == [])
        #expect(phone.mock.pump.arrivals.filter { $0.signedTime != nil }.count == writes)
        let tslim = Phone()
        let other = try await made(tslim, await connected(tslim))
        #expect(other.pump?.model == .tslimX2 && other.pump?.missing.contains("Pump reminders") == true)
    }

    // MARK: By itself

    private func automatic(_ phone: Phone, folder: URL, key: BackupKey? = nil, paired: Bool = true) async throws
        -> AppModel
    {
        let secrets = MemorySecretStore()
        let model = await phone.launch(paired: paired) { env in
            env.isMock = false
            env.backupSecrets = secrets
            env.iCloudFolder = { folder }
        }
        if paired {
            _ = await phone.until(model) { model.pump.link == .connected }
            await phone.run(model, for: 40)
        }
        #expect(model.automaticBackup.turnOn(key: key, folder: nil))
        return model
    }

    private func files(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func itSavesByItselfAndOnlyWhatChanged() async throws {
        let phone = Phone(profile: .mobi())
        let folder = phone.directory.appendingPathComponent("cloud")
        let model = try await automatic(phone, folder: folder, key: try BackupFileTests.key())
        await phone.driving(model) { await model.backUpIfChanged() }
        #expect(files(folder).count == 1 && model.automaticBackup.problem == nil)
        let name = try #require(files(folder).first)
        let first = try Data(contentsOf: folder.appendingPathComponent(name))
        let contents = try BackupFile.open(first, passphrase: BackupFileTests.passphrase)
        #expect(contents.pump?.missing == [] && contents.pump?.profiles?.value.active == "Weekday")
        let savedAt = model.automaticBackup.lastSavedAt

        await phone.run(model, for: 60)
        await phone.driving(model) { await model.backUpIfChanged() }
        #expect(model.automaticBackup.lastSavedAt == savedAt)
        #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == first)

        // The same day's file is written over with a change.
        model.settings.showStats.toggle()
        await phone.driving(model) { await model.backUpIfChanged() }
        #expect(files(folder) == [name] && model.automaticBackup.lastSavedAt != savedAt)
        // And the next day has its own.
        await phone.run(model, for: 90_000, step: 9000)
        _ = await phone.until(model) { model.pump.link == .connected }
        model.settings.showStats.toggle()
        await phone.driving(model) { await model.backUpIfChanged() }
        #expect(files(folder).count == 2 && files(folder).contains(name))
    }

    /// A new phone, the same day: the backup it is to be restored from isn't written over by its own empty settings.
    @Test func aNewPhoneNeverReplacesTheOldOnesBackup() async throws {
        let old = Phone(profile: .mobi())
        let folder = old.directory.appendingPathComponent("cloud")
        let first = try await automatic(old, folder: folder)
        first.settings.showStats = true
        await old.driving(first) { await first.backUpIfChanged() }
        let name = try #require(files(folder).first)
        let kept = try Data(contentsOf: folder.appendingPathComponent(name))

        let new = Phone(profile: .mobi())
        let second = try await automatic(new, folder: folder, paired: false)
        await second.backUpIfChanged()
        #expect(files(folder).count == 2)
        #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == kept)
        #expect(await second.automaticBackup.found().count == 2)
        #expect(try await second.automaticBackup.read(name) == kept)
    }

    @Test func anotherPumpTheSameDayHasItsOwnFile() {
        typealias A = AutomaticBackup
        let first = A.name(day: "2027-01-15", taken: [], last: nil)
        #expect(first == "faBolus-backup-2027-01-15.fabolusbackup")
        #expect(A.name(day: "2027-01-15", taken: [first], last: first) == first)
        let second = A.name(day: "2027-01-15", taken: [first], last: nil)
        #expect(second == "faBolus-backup-2027-01-15-2.fabolusbackup")
        #expect(A.name(day: "2027-01-16", taken: [first], last: first) == "faBolus-backup-2027-01-16.fabolusbackup")
        #expect(BackupFolder.isNewer(second, first) && !BackupFolder.isNewer(first, second))
        #expect(BackupFolder.isNewer(A.name(day: "2027-01-16", taken: [], last: nil), second))
    }

    /// It says so, and never saves unencrypted in place of encrypted.
    @Test func whatStopsItIsSaid() async throws {
        let phone = Phone(profile: .mobi())
        let folder = phone.directory.appendingPathComponent("cloud")
        let secrets = MemorySecretStore()
        let model = await phone.launch(paired: false) { env in
            env.isMock = false
            env.backupSecrets = secrets
            env.iCloudFolder = { folder }
        }
        #expect(model.automaticBackup.turnOn(key: try BackupFileTests.key(), folder: nil))
        try secrets.setSecret(nil, for: "key")
        await model.backUpIfChanged()
        #expect(files(folder).isEmpty && model.automaticBackup.problem?.contains("passphrase") == true)

        let gone = await Phone().launch(paired: false) { $0.isMock = false }
        #expect(gone.automaticBackup.turnOn(key: nil, folder: nil))
        await gone.backUpIfChanged()
        #expect(gone.automaticBackup.problem?.contains("iCloud") == true)
        gone.automaticBackup.turnOff()
        #expect(!gone.automaticBackup.isOn && gone.automaticBackup.problem == nil)
    }

    /// A folder the user picked, and then deleted, isn't made again where they would never look.
    @Test func aChosenFolderThatIsGoneIsSaid() async throws {
        let phone = Phone()
        let folder = phone.directory.appendingPathComponent("Mine")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = await phone.launch(paired: false) { $0.isMock = false }
        #expect(model.automaticBackup.turnOn(key: nil, folder: folder))
        #expect(model.automaticBackup.place == .folder("Mine"))
        await model.backUpIfChanged()
        #expect(files(folder).count == 1)
        try FileManager.default.removeItem(at: folder)
        model.settings.showStats.toggle()
        await model.backUpIfChanged()
        #expect(model.automaticBackup.problem != nil && files(folder).isEmpty)
    }

    /// Opens once, for a folder that takes its time or never answers.
    private actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var asked = 0
        func pass() async {
            asked += 1
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }
        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// A save for the old place that ends after the place changed isn't taken for one in the new place.
    @Test func aSaveUnderWayIsNotTakenForTheNewPlaces() async throws {
        let phone = Phone(), gate = Gate()
        let cloud = phone.directory.appendingPathComponent("cloud")
        let mine = phone.directory.appendingPathComponent("Mine")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        let model = await phone.launch(paired: false) { env in
            env.isMock = false
            env.backupSecrets = MemorySecretStore()
            env.iCloudFolder = {
                await gate.pass()
                return cloud
            }
        }
        let backup = model.automaticBackup
        #expect(backup.turnOn(key: nil, folder: nil))
        let slow = Task { await model.backUpIfChanged() }
        while await gate.asked == 0 { await Task.yield() }
        #expect(backup.turnOn(key: try BackupFileTests.key(), folder: mine))
        await gate.open()
        await slow.value
        #expect(files(mine).isEmpty && backup.lastSavedAt == nil && backup.problem == nil)
        await model.backUpIfChanged()
        let name = try #require(files(mine).first)
        #expect(try BackupFile.isEncrypted(Data(contentsOf: mine.appendingPathComponent(name))))
        #expect(backup.lastSavedAt != nil && files(cloud).isEmpty)
    }

    /// A folder that never answers holds up only the backup.
    @Test func aFolderThatHangsHoldsUpNothingElse() async throws {
        let phone = Phone(), gate = Gate()
        let model = await phone.launch(paired: false) { env in
            env.isMock = false
            env.iCloudFolder = {
                await gate.pass()
                return nil
            }
        }
        #expect(model.automaticBackup.turnOn(key: nil, folder: nil))
        await model.sceneChanged(active: true)
        while await gate.asked == 0 { await Task.yield() }
        // Both come back with the backup still waiting, and no second one begins.
        await model.sceneChanged(active: false)
        await model.sceneChanged(active: true)
        #expect(await gate.asked == 1 && model.automaticBackup.lastSavedAt == nil)
        // Nor does it hold back a restore.
        #expect(!model.backingUp)
        await gate.open()
    }

    /// With the pump away, the settings it last said go in, and the backup says how old they are.
    @Test func settingsFromLongAgoSayWhenTheyWereRead() async throws {
        let phone = Phone(profile: .mobi())
        let model = await connected(phone)
        let fresh = try await made(phone, model)
        #expect(try #require(fresh.pump).readLongBefore(fresh.madeAt, by: 3600) == nil)
        phone.mock.pump.inRange = false
        phone.mock.transport.drop()
        await phone.run(model, for: 3 * 86_400, step: 21_600)
        let later = try await made(phone, model)
        let old = try #require(later.pump?.readLongBefore(later.madeAt, by: 2 * 86_400))
        #expect(old.readAt <= fresh.madeAt && later.pump?.missing == [])
        #expect(old.names.contains("Profiles") && old.names.contains(PumpRestore.Group.sounds.title))
        #expect(try #require(later.pump?.readAt(.limits)) <= later.madeAt)
    }

    /// The practice pump's settings are nobody's.
    @Test func thePracticePumpIsNeverBackedUpByItself() async throws {
        let phone = Phone(profile: .mobi())
        let folder = phone.directory.appendingPathComponent("cloud")
        let model = await phone.launch { $0.iCloudFolder = { folder } }
        #expect(model.automaticBackup.turnOn(key: nil, folder: nil))
        await model.backUpIfChanged()
        #expect(files(folder).isEmpty)
    }

    @Test func aFocusesSoundsAreNotTheUsersOwn() {
        var planner = PumpSoundsFocusPlanner()
        let loud = PumpSoundsSetting(
            sounds: PumpSounds(quickBolus: 0, bolus: 0, reminders: 0, alerts: 0, alarms: 0), cgm: .normal)
        #expect(planner.own(loud) == loud)
        var ask = PumpSoundsAsk()
        ask.sounds[.alerts] = .vibrate
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let open = PumpSoundsFocusPlanner.Conditions(offered: true, enabled: true, waiting: nil, focusReadAt: now)
        guard case .send(let send) = planner.update(asks: ask, conditions: open, now: now) else {
            Issue.record("nothing to send")
            return
        }
        _ = planner.willSend(send, over: loud)
        var quiet = loud
        quiet.sounds.alerts = PumpSoundOption.vibrate.rawValue
        #expect(planner.own(quiet) == loud)
    }
}
