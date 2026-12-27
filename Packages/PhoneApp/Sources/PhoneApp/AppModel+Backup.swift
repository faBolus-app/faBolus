import Foundation
import GlucoseSources
import HueLights
import NightscoutUpload
import PumpSession
import faBolusCore

/// What this phone keeps beside the automatic backups: the pump's settings as last read whole, so a launch that hasn't read
/// them again doesn't make a backup without them, and a pump's settings from a backup that wait for a pump. Health data, in
/// one file that "Forget the pump and delete data" deletes.
struct BackupKeeping: Codable, Equatable {
    struct Waiting: Codable, Equatable {
        var madeAt: Date
        var pump: PumpSettingsBackup
    }

    /// Which pump `pump` was read from: its place in this phone's Bluetooth, and nothing that leaves the phone.
    var pumpID: String?
    var pump: PumpSettingsBackup?
    var readAt: Date?
    var waiting: Waiting?

    static func load(_ url: URL?) -> BackupKeeping {
        guard let url, let data = try? Data(contentsOf: url) else { return BackupKeeping() }
        return (try? BackupFile.decoder.decode(BackupKeeping.self, from: data)) ?? BackupKeeping()
    }

    func save(_ url: URL?) {
        guard let url else { return }
        do {
            try BackupFile.encoder.encode(self).write(
                to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { appLog.error("backup keeping not saved: \(error)") }
    }
}

// MARK: - Backing up

extension AppModel {
    /// Every group of the pump's settings: with these, every profile is read too.
    static let everyPumpGroup: [PumpRestore.Group] = [
        .limits, .controlIQ, .sleepSchedules, .lowInsulin, .glucoseAlerts, .reminders, .sounds, .buttonBolus
    ]
    static let backupKeepingName = "backup-keeping.json"
    /// How often the pump's settings no routine read brings are read for the automatic backup.
    static let backupReadInterval: TimeInterval = 86_400

    /// A backup now, with the pump's settings read first where that can be done. What couldn't be read now is as the pump
    /// last said, and what it never said isn't there (`PumpSettingsBackup.missing`).
    public func makeBackup() async -> BackupContents {
        if pairing != nil { await readForBackup(byUser: true) }
        return await backupContents()
    }

    /// `makeBackup` as a file to save anywhere, or why it can't be made.
    public nonisolated static func backupData(_ contents: BackupContents, passphrase: String?) async -> Result<
        Data, BackupFile.Problem
    > {
        await Task.detached {
            do {
                guard let passphrase else { return .success(try BackupFile.data(contents, key: nil)) }
                guard let key = BackupKey(passphrase: passphrase) else { return .failure(.wouldNotOpen) }
                return .success(try BackupFile.data(contents, key: key))
            } catch { return .failure(error as? BackupFile.Problem ?? .wouldNotOpen) }
        }.value
    }

    /// The name a file made by hand is offered with.
    public func backupName(_ contents: BackupContents) -> String {
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(contents.madeAt)
        return "faBolus-backup-\(day)"
    }

    /// Reads the pump's settings whole, on a pump set from the phone, with no bolus about. It only asks. By itself, the
    /// reads wait behind everything else, and the limits and Control-IQ are as the routine reads last had them.
    @discardableResult
    private func readForBackup(byUser: Bool) async -> Bool {
        guard offersPumpAlerts, pump.link == .connected, await !bolusGoingOrUnsettled() else { return false }
        let read = byUser ? await session.readForRestore(Self.everyPumpGroup) : await session.readAllSettings()
        guard read else { return false }
        keepBackup { $0.readAt = now }
        return true
    }

    private func backupContents() async -> BackupContents {
        BackupContents(
            madeAt: now, appVersion: Self.appVersion, app: await appSettingsBackup(), pump: await pumpSettingsBackup())
    }

    /// The pump's settings as last read, with the user's own sounds while a Focus has set others.
    private func pumpSettingsBackup() async -> PumpSettingsBackup? {
        guard let pairing else { return nil }
        // The session's own: what it just read reaches `pump` a little later.
        var read = PumpSettingsBackup(await session.state)
        read.model = pairing.model
        if let sounds = read.sounds, let cgm = read.cgmSound {
            let own = pumpSoundsFocusPlanner.own(PumpSoundsSetting(sounds: sounds.value, cgm: cgm.value))
            read.sounds?.value = own.sounds
            read.cgmSound?.value = own.cgm
        }
        let id = pairing.peripheralID.uuidString
        let whole = read.filled(from: backupKeeping.pumpID == id ? backupKeeping.pump : nil)
        guard !whole.isEmpty else { return nil }
        keepBackup {
            if $0.pumpID != id { $0.readAt = nil }
            $0.pumpID = id
            $0.pump = whole
        }
        return whole
    }

    private func appSettingsBackup() async -> AppSettingsBackup {
        var lights = hueLights.settings
        lights.targets = []
        let macs = environment.pairedMacs()
        return AppSettingsBackup(
            settings: settings.settledBackupValues(), alerts: await alertPolicy(), hue: lights,
            backupCGM: glucoseSources.selectedID,
            nightscout: UploadChoices.Choice.allCases.filter(nightscout.isOn).map(\.rawValue),
            macsMayBolus: settings.macsMayBolus.compactMap { macs[$0] }.sorted(), connections: connections)
    }

    /// What is paired or signed in to now.
    private var connections: [AppSettingsBackup.Connection] {
        AppSettingsBackup.Connection.allCases.filter {
            switch $0 {
            case .pump: return pairing != nil
            case .mac: return !environment.pairedMacs().isEmpty
            case .hue: return hueLights.bridge != nil
            case .nightscout: return nightscout.connection != nil
            case .dexcomShare: return glucoseSources.account.credentials != nil
            case .transmitterID: return glucoseSources.settings.g6TransmitterID != nil
            }
        }
    }

    func keepBackup(_ change: (inout BackupKeeping) -> Void) {
        var next = backupKeeping
        change(&next)
        guard next != backupKeeping else { return }
        backupKeeping = next
        next.save(environment.dataDirectory?.appendingPathComponent(Self.backupKeepingName))
    }

    // MARK: By itself

    /// `backUpIfChanged` without waiting for it: a pump that answers slowly, or a folder that doesn't, must hold up nothing
    /// else the app does each minute or as it opens.
    func startBackUpIfChanged() {
        guard automaticBackup.isOn, !backingUp else { return }
        Task { await backUpIfChanged() }
    }

    /// Makes the automatic backup when something changed: asked each minute and as faBolus opens. Only while it is open, and
    /// never with the practice pump, whose settings are nobody's.
    func backUpIfChanged() async {
        guard !isMock, launched, sceneActive == true, automaticBackup.mayTry, !backingUp, !restoringPump else { return }
        // Only while the pump is read: a file that is slow to be written must not hold back a restore.
        backingUp = true
        await readPumpForAutomaticBackup()
        let contents = await backupContents()
        backingUp = false
        // A pump that hasn't been read yet is waited for: a backup without it would look whole and not be.
        guard pairing == nil || contents.pump != nil, automaticBackup.isNews(contents) else { return }
        await automaticBackup.save(contents, pump: pairing?.peripheralID.uuidString)
    }

    /// The daily read, and one sooner for another pump or an active profile that isn't as it was kept.
    private func readPumpForAutomaticBackup() async {
        guard let pairing, offersPumpAlerts, environment.uptime() >= nextBackupRead else { return }
        let kept = backupKeeping
        let active = pump.profile.map { PumpSettingsBackup.Profile($0.value) }
        let profiles = kept.pump?.profiles?.value
        let knowsActive = active.map { a in profiles?.active == a.name && profiles?.list.contains(a) == true } ?? true
        let isRecent = kept.readAt.map { $0 <= now && now.timeIntervalSince($0) < Self.backupReadInterval } ?? false
        guard kept.pumpID != pairing.peripheralID.uuidString || !isRecent || !knowsActive else { return }
        if await !readForBackup(byUser: false) { nextBackupRead = environment.uptime() + 30 * 60 }
    }

    /// "Back up now": the same, whether or not anything changed.
    public func backUpNow() async -> Bool {
        guard automaticBackup.isOn, !backingUp else { return false }
        backingUp = true
        let contents = await makeBackup()
        backingUp = false
        return await automaticBackup.save(contents, pump: pairing?.peripheralID.uuidString)
    }
}

// MARK: - Restoring the app's settings

/// What restoring a backup's app settings would do, for the user to read before it is done.
public struct AppSettingsReview: Sendable, Hashable {
    public struct Change: Sendable, Hashable, Identifiable {
        public let title: String
        public let now: String
        public let backup: String
        public var id: String { title }
    }

    /// What may change the pump or dose, one by one.
    public let permissions: [Change]
    /// Where the rest of what changes is, by the name of its place in Settings.
    public let places: [String]
    /// What it can't bring, said rather than left out.
    public let notes: [String]
    /// What has to be paired or signed in to again.
    public let again: [String]

    public var changesNothing: Bool { permissions.isEmpty && places.isEmpty }
}

extension AppModel {
    /// Opens a backup file. Nothing is changed.
    public nonisolated static func openBackup(_ data: Data, passphrase: String?) async -> Result<
        BackupContents, BackupFile.Problem
    > {
        await Task.detached {
            do {
                let contents = try BackupFile.open(data, passphrase: passphrase)
                guard await AppSettings.accepts(contents.app.settings) else { return .failure(.unreadable) }
                return .success(contents)
            } catch { return .failure(error as? BackupFile.Problem ?? .damaged) }
        }.value
    }

    /// Reads a file the user picked.
    public nonisolated static func readBackupFile(_ url: URL) async -> Result<Data, BackupFile.Problem> {
        await Task.detached {
            do { return .success(try BackupFolder.readPicked(url)) } catch {
                return .failure(error as? BackupFile.Problem ?? .damaged)
            }
        }.value
    }

    public func review(_ backup: AppSettingsBackup) async -> AppSettingsReview {
        let current = settings.backupValues()
        var permissions: [AppSettingsReview.Change] = []
        var places: Set<BackupRule.Place> = []
        for key in AppSettings.Key.allCases {
            guard let saved = backup.settings[key.rawValue], let now = current[key.rawValue], saved != now else {
                continue
            }
            switch key.backup {
            case .saved(let place, _): places.insert(place)
            case .permission(let title, let field):
                permissions.append(.init(title: title, now: field.words(now), backup: field.words(saved)))
            case .macs, .left: break
            }
        }
        if backup.alerts != (await alertPolicy()) { places.insert(.alerts) }
        var names = BackupRule.Place.allCases.filter(places.contains).map(\.rawValue)
        if restoredHue(backup.hue) != hueLights.settings { names.append("Hue lights") }
        if backup.backupCGM != glucoseSources.selectedID { names.append("Backup CGM") }
        var notes: [String] = []
        let macs = macPlaces(backup)
        if macs != settings.macsMayBolus.intersection(environment.pairedMacs().keys) {
            func count(_ n: Int) -> String { n == 0 ? "None" : n == 1 ? "1 Mac" : "\(n) Macs" }
            permissions.append(
                .init(title: "Bolus from your Mac", now: count(settings.macsMayBolus.count), backup: count(macs.count)))
        }
        if macs.count < backup.macsMayBolus.count {
            notes.append(
                "A Mac that could bolus isn’t paired with this iPhone the way it was. Pair it, then allow bolusing for it "
                    + "under Where you can bolus.")
        }
        if !backup.nightscout.isEmpty {
            notes.append(
                "Nightscout uploads stay as they are on this iPhone. The backup had \(backup.nightscout.count) on.")
        }
        let held = Set(connections)
        return AppSettingsReview(
            permissions: permissions, places: names, notes: notes,
            again: backup.connections.filter { !held.contains($0) }.map(\.again))
    }

    /// The lights this phone has, in the backup's colors.
    private func restoredHue(_ saved: HueSettings) -> HueSettings {
        var next = saved
        next.targets = hueLights.settings.targets
        return next
    }

    /// The places of the Macs the backup lets bolus that are paired here by the same pairing.
    private func macPlaces(_ backup: AppSettingsBackup) -> Set<Int> {
        Set(environment.pairedMacs().filter { backup.macsMayBolus.contains($0.value) }.map(\.key))
    }

    /// Restores the app's settings, all of them or none. Nothing is sent to the pump, and the bolus record isn't touched.
    public func restore(_ backup: AppSettingsBackup) async -> Bool {
        guard settings.restore(backup.settings) else { return false }
        settings.macsMayBolus = macPlaces(backup)
        await setAlertPolicy(backup.alerts)
        hueLights.settings = restoredHue(backup.hue)
        if let id = backup.backupCGM, glucoseSources.descriptor(id: id) == nil { return true }
        await backupSourcePicked(backup.backupCGM)
        return true
    }
}
