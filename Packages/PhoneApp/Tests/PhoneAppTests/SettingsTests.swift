import Alerts
import Foundation
import GlucoseSources
import RemoteHost
import RemoteProtocol
import Testing
import StatusContent
import faBolusCore

@testable import PhoneApp

@MainActor
@Suite struct FirstLaunchWipeTests {
    /// The first launch over the old app removes its settings, App Group files and Keychain items, keeps
    /// this app's own ledger, and runs once.
    @Test func theFirstLaunchRemovesTheOldAppsDataOnce() throws {
        let phone = Phone()
        let domain = "wipe-standard-\(UUID().uuidString)", group = "wipe-group-\(UUID().uuidString)"
        let standard = try #require(UserDefaults(suiteName: domain))
        let groupDefaults = try #require(UserDefaults(suiteName: group))
        defer {
            standard.removePersistentDomain(forName: domain)
            groupDefaults.removePersistentDomain(forName: group)
        }
        standard.set(true, forKey: "garminBolusEnabled")
        groupDefaults.set(Data([1]), forKey: "widgetSnapshot")
        let dir = phone.directory
        for name in ["remote-bolus-ledger.json", "alert-state.json", "bolus-ledger.json"] {
            try Data("{}".utf8).write(to: dir.appendingPathComponent(name))
        }
        var keychainClears = 0
        let wipe = FirstLaunchWipe(
            standard: standard, standardDomain: domain, appGroupID: group, appGroupDirectory: dir,
            clearKeychain: { keychainClears += 1 })
        #expect(wipe.runIfNeeded())
        #expect(standard.object(forKey: "garminBolusEnabled") == nil)
        #expect(UserDefaults(suiteName: group)?.object(forKey: "widgetSnapshot") == nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(left == ["bolus-ledger.json", FirstLaunchWipe.markerName])
        #expect(keychainClears == 1)

        standard.set(true, forKey: "garminBolusEnabled")
        #expect(!wipe.runIfNeeded())
        #expect(standard.bool(forKey: "garminBolusEnabled"))
        #expect(keychainClears == 1)
    }

    /// Settings that read as empty, as before the phone's first unlock, never make a launch a first one
    /// while this app's mark is there: the pairing and everything else stay.
    @Test func emptySettingsBesideTheMarkWipeNothing() throws {
        let phone = Phone()
        let domain = "wipe-standard-\(UUID().uuidString)"
        let standard = try #require(UserDefaults(suiteName: domain))
        defer { standard.removePersistentDomain(forName: domain) }
        let dir = phone.directory
        var keychainClears = 0
        let wipe = FirstLaunchWipe(
            standard: standard, standardDomain: domain, appGroupID: nil, appGroupDirectory: dir,
            clearKeychain: { keychainClears += 1 })
        #expect(wipe.runIfNeeded())
        try Data("{}".utf8).write(to: dir.appendingPathComponent("pump-session.json"))
        // The settings read as empty: the setting that says the wipe ran is gone.
        standard.removePersistentDomain(forName: domain)
        #expect(!wipe.isNeeded)
        #expect(!wipe.runIfNeeded())
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pump-session.json").path))
        #expect(keychainClears == 1)
    }

    /// An install from before the mark gets it on its next launch, so a later launch with empty settings
    /// wipes nothing either.
    @Test func anEarlierInstallIsMarkedOnItsNextLaunch() throws {
        let phone = Phone()
        let domain = "wipe-standard-\(UUID().uuidString)"
        let standard = try #require(UserDefaults(suiteName: domain))
        defer { standard.removePersistentDomain(forName: domain) }
        standard.set(true, forKey: FirstLaunchWipe.doneKey)
        let wipe = FirstLaunchWipe(
            standard: standard, standardDomain: domain, appGroupID: nil, appGroupDirectory: phone.directory,
            clearKeychain: {})
        #expect(!wipe.runIfNeeded())
        #expect(
            FileManager.default.fileExists(
                atPath: phone.directory.appendingPathComponent(FirstLaunchWipe.markerName).path))
        standard.removePersistentDomain(forName: domain)
        #expect(!wipe.runIfNeeded())
    }

    /// Nothing is built before the phone's first unlock: a Keychain that refuses its items says no, and so
    /// does a probe file that can't be read. Otherwise the probe is written once and read after.
    @Test func theFirstUnlockIsJudgedFromTheKeychainAndAProbe() throws {
        let phone = Phone()
        #expect(!FirstUnlock(directory: phone.directory, keychainLocked: { true }).hasHappened())
        let unlocked = FirstUnlock(directory: phone.directory, keychainLocked: { false })
        #expect(unlocked.hasHappened())
        let probe = phone.directory.appendingPathComponent(FirstUnlock.probeName)
        #expect(FileManager.default.fileExists(atPath: probe.path))
        #expect(unlocked.hasHappened())
        // A probe there that can't be read, as before the first unlock.
        try FileManager.default.removeItem(at: probe)
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
        #expect(!unlocked.hasHappened())
        // An app the user has open writes it again.
        try FileManager.default.removeItem(at: probe)
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
        unlocked.repair()
        #expect(unlocked.hasHappened())
        // No App Group folder: nothing to judge from, so only an open app builds.
        #expect(!FirstUnlock(directory: nil, keychainLocked: { false }).hasHappened())
    }

    /// The mark beside settings that read as unset says they can't be read yet: nothing is built on them. An
    /// app the user has open (whose settings read) writes the setting again.
    @Test func theMarkBesideUnsetSettingsSaysTheyCantBeReadYet() throws {
        let phone = Phone()
        let domain = "wipe-standard-\(UUID().uuidString)"
        let standard = try #require(UserDefaults(suiteName: domain))
        defer { standard.removePersistentDomain(forName: domain) }
        let wipe = FirstLaunchWipe(
            standard: standard, standardDomain: domain, appGroupID: nil, appGroupDirectory: phone.directory,
            clearKeychain: {})
        #expect(!wipe.settingsLookUnread)
        #expect(wipe.runIfNeeded())
        #expect(!wipe.settingsLookUnread)
        standard.removePersistentDomain(forName: domain)
        #expect(wipe.settingsLookUnread)
        #expect(!wipe.runIfNeeded())
        #expect(!wipe.settingsLookUnread)
        #expect(standard.bool(forKey: FirstLaunchWipe.doneKey))
    }

    /// A launch that wiped withdraws every notification the old app left scheduled and clears the history
    /// store; a later launch doesn't.
    @Test func aWipingLaunchWithdrawsTheOldAppsNotifications() async throws {
        let phone = Phone()
        let domain = "wipe-standard-\(UUID().uuidString)"
        let standard = try #require(UserDefaults(suiteName: domain))
        defer { standard.removePersistentDomain(forName: domain) }
        let wipe = FirstLaunchWipe(
            standard: standard, standardDomain: domain, appGroupID: nil, appGroupDirectory: phone.directory,
            clearKeychain: {})
        let first = await phone.launch(wipe: wipe)
        #expect(first.wipedOnLaunch)
        #expect(await phone.notifications.removedAll >= 1)
        let removed = await phone.notifications.removedAll
        await first.shutdown()
        let second = await phone.launch(wipe: wipe)
        #expect(!second.wipedOnLaunch)
        #expect(await phone.notifications.removedAll == removed)
        await second.shutdown()
    }
}

@MainActor
@Suite struct SettingsPersistenceTests {
    @Test func settingsSurviveARelaunch() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        #expect(s.showBasal)
        #expect(s.glucosePlotStyle == .dots)
        s.bolusIncrement = 0.5
        s.carbIncrement = 10
        s.defaultBolusMode = .units
        s.glucoseStaleMinutes = 10
        s.glucoseHideDelayMinutes = 30
        s.pumpStatusStaleMinutes = 30
        s.remoteBolusLimitUnits = 5
        s.garminBolusEnabled = true
        s.liveActivityBolusEnabled = true
        s.macsMayBolus = [0, 2]
        s.appleWatchBolusEnabled = true
        var watch = AppleWatchLayout()
        watch.screens = ["details", "glance"]
        watch.opensOn = "details"
        watch.bolusMode = .units
        watch.details = []
        watch.chartHours = [6]
        watch.plotFloor = 50
        watch.plotCeiling = 250
        s.appleWatchLayout = watch
        s.detailsOrder = ["autoCorrection", "iob"]
        s.complicationNames = true
        s.watchPlotFloor = 50
        s.watchPlotCeiling = 250
        s.showBasal = false
        s.glucosePlotStyle = .line
        #expect(!s.showPumpCGMAlertLimits)
        s.showPumpCGMAlertLimits = true
        var layout = LiveActivityLayout()
        layout.style = .classic
        layout.fields = [.glucose, .lastAutoCorrection]
        s.liveActivityLayout = layout
        #expect(!s.controlIQFollowsFocus)
        s.controlIQFollowsFocus = true
        #expect(!s.pumpSoundsFollowFocus)
        s.pumpSoundsFollowFocus = true
        #expect(!s.bedtimeCheck.isOn)
        let bedtime = BedtimeCheckSettings(triggers: [.focus, .time], bedtimeMinutes: 23 * 60, checksCGM: false)
        s.bedtimeCheck = bedtime
        let r = AppSettings(defaults: defaults)
        #expect(r.bedtimeCheck == bedtime)
        #expect(r.bolusIncrement == 0.5)
        #expect(r.carbIncrement == 10)
        #expect(r.defaultBolusMode == .units)
        #expect(r.freshness.glucoseStaleAfter == 600)
        #expect(r.freshness.glucoseHideAfter == 2400)
        #expect(r.freshness.pumpStatusStaleAfter == 1800)
        #expect(r.freshness.insulinOnBoardStaleAfter == FreshnessThresholds.standard.insulinOnBoardStaleAfter)
        #expect(r.freshness.therapyStaleAfter == FreshnessThresholds.standard.therapyStaleAfter)
        #expect(r.remoteBolusLimitUnits == 5)
        #expect(r.garminBolusEnabled)
        #expect(r.liveActivityBolusEnabled)
        #expect(r.macsMayBolus == [0, 2])
        #expect(r.appleWatchBolusEnabled && r.appleWatchLayout == watch)
        #expect(r.access(capabilities: .tslimX2).macBolusEnabled)
        #expect(r.access(capabilities: .tslimX2).liveActivityBolusEnabled)
        #expect(r.detailsOrder == ["autoCorrection", "iob"])
        #expect(r.complicationNames)
        #expect(r.watchPlotFloor == 50 && r.watchPlotCeiling == 250)
        #expect(!r.showBasal)
        #expect(r.glucosePlotStyle == .line)
        #expect(r.showPumpCGMAlertLimits)
        #expect(r.liveActivityLayout == layout)
        #expect(r.controlIQFollowsFocus)
        #expect(r.pumpSoundsFollowFocus)
        r.remoteBolusLimitUnits = nil
        #expect(AppSettings(defaults: defaults).remoteBolusLimitUnits == nil)
    }

    /// A fields list saved with a field more than once (the settings screen could add one again and again)
    /// reads back with each field once, so the Live Activity doesn't show it twice.
    @Test func aLiveActivityFieldSavedTwiceReadsOnce() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        s.liveActivityLayout.fields = [.glucose, .iob, .lastBolus, .lastBolus, .iob, .lastBolus]
        #expect(AppSettings(defaults: defaults).liveActivityLayout.fields == [.glucose, .iob, .lastBolus])
    }

    /// A Details list with every row hidden stays empty; it doesn't come back full at the next launch.
    @Test func anEmptiedDetailsListStaysEmpty() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        #expect(s.watchDetailsOrder.suffix(2) == ["alerts", "version"], "what the watch always showed")
        s.detailsOrder = []
        s.watchDetailsOrder = []
        let r = AppSettings(defaults: defaults)
        #expect(r.detailsOrder.isEmpty && r.watchDetailsOrder.isEmpty)
        #expect(r.watchPreferences.detailsOrder.isEmpty)
    }

    /// The clock screen's places survive a relaunch, an emptied screen stays empty, and what another version saved
    /// for one field doesn't reset the others.
    @Test func theWatchsClockScreenSurvivesARelaunch() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        #expect(s.watchClock == WatchClockPreferences())
        #expect(s.watchClock.item(at: .top) == .date && s.watchClock.shownCount == 1)
        s.watchClock.show(.reservoir, at: .left)
        s.watchClock.setStyle(.icon, at: .left)
        s.watchClock.show(.battery, at: .left)
        s.watchClock.show(nil, at: .top)
        s.watchClock.reservoirFullUnits = 250
        #expect(!s.watchClock.analog)
        s.watchClock.analog = true
        s.watchClock.hands = "leaf"
        s.watchClock.dial = "diver"
        s.watchClock.secondHand = true
        s.watchClock.glucoseDial = true
        #expect(s.watchClock.bolusPlace == nil && !s.watchClockAfterBolus)
        s.watchClock.bolusPlace = "bottomLeft"
        s.watchClockAfterBolus = true
        var r = AppSettings(defaults: defaults)
        #expect(r.watchClock == s.watchClock)
        #expect(r.watchClock.places == ["left": .init(item: "battery", style: "icon")])
        #expect(r.watchClock.reservoirFullUnits == 250)
        #expect(r.watchPreferences.clock == r.watchClock)
        #expect(r.watchClock.bolusPlace == "bottomLeft" && r.watchPreferences.clockAfterBolus)
        r.watchClock.show(nil, at: .left)
        r = AppSettings(defaults: defaults)
        #expect(r.watchClock.places.isEmpty)
        defaults.set(Data(#"{"places":7,"plainColors":true}"#.utf8), forKey: AppSettings.Key.watchClock.rawValue)
        r = AppSettings(defaults: defaults)
        #expect(r.watchClock.plainColors && r.watchClock.places == WatchClockPreferences().places)
    }

    /// An icon is offered without its circle only where its picture says something, and a value that takes no such
    /// style falls back to icon and value.
    @Test func anIconStandsAloneOnlyWhereItSaysSomething() {
        #expect(ClockPlaceToken.left.styles(for: .battery, analog: false).contains(.bareIcon))
        #expect(!ClockPlaceToken.left.styles(for: .steps, analog: false).contains(.bareIcon))
        #expect(!ClockPlaceToken.left.styles(for: .iob, analog: false).contains(.icon))
        #expect(!ClockPlaceToken.bottom.styles(for: .battery, analog: false).contains(.bareIcon))
        var clock = WatchClockPreferences()
        clock.show(.battery, at: .left)
        clock.setStyle(.bareIcon, at: .left)
        clock.show(.reservoir, at: .left)
        #expect(clock.style(at: .left) == .bareIcon)
        clock.show(.steps, at: .left)
        #expect(clock.style(at: .left) == .both)
        // The bottom is a circle on the analog face and a line with the digital time: a style only one of them has
        // is kept for it, and the other draws what it can.
        clock.analog = true
        clock.show(.battery, at: .bottom)
        clock.setStyle(.bareIcon, at: .bottom)
        #expect(clock.style(at: .bottom) == .bareIcon && clock.style(at: .top) == .both)
        clock.analog = false
        #expect(clock.style(at: .bottom) == .both && clock.style(at: .top) == .value)
    }

    /// The date can be one line at the top of the analog face. The digital time's top is a line already, and what takes
    /// the date's place has no such style.
    @Test func theDateCanBeOneLineAtTheTopOfTheAnalogFace() {
        for place in ClockPlaceToken.allCases {
            #expect(place.styles(for: .date, analog: true).contains(.line) == (place == .top))
            #expect(!place.styles(for: .date, analog: false).contains(.line))
        }
        #expect(!ClockPlaceToken.top.styles(for: .battery, analog: true).contains(.line))
        var clock = WatchClockPreferences()
        clock.analog = true
        clock.setStyle(.line, at: .top)
        #expect(clock.style(at: .top) == .line)
        clock.analog = false
        #expect(clock.style(at: .top) == .value)
        clock.analog = true
        clock.show(.battery, at: .top)
        #expect(clock.style(at: .top) == .both)
    }

    /// Every value the watch can show is offered, once.
    @Test func everyClockItemIsOfferedOnce() {
        let offered = WatchClockChoices.groups.flatMap(\.items)
        #expect(offered.count == Set(offered).count)
        #expect(Set(offered) == Set(ClockItemToken.allCases))
    }

    /// From when there was one Mac: allowed then, it still is, as the first of several. Once anything changes, the old
    /// switch is gone, so no earlier version finds bolusing allowed that isn't.
    @Test func theOneMacsSwitchBecomesTheFirstMacs() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "macBolusEnabled")
        let s = AppSettings(defaults: defaults)
        #expect(s.macsMayBolus == [0])
        s.macsMayBolus.remove(0)
        #expect(defaults.object(forKey: "macBolusEnabled") == nil)
        #expect(AppSettings(defaults: defaults).macsMayBolus.isEmpty)
    }

    /// Each Mac's requests are judged by its own switch.
    @Test func oneMacsSwitchNeverOpensAnothers() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        s.macsMayBolus = [1]
        func mayBolus(_ peer: RemotePeer) -> Bool {
            s.remoteSettings(for: peer, capabilities: .tslimX2, freshness: .standard).access.macBolusEnabled
        }
        #expect(mayBolus(.mac(1)))
        #expect(!mayBolus(.mac(0)) && !mayBolus(.mac(2)) && !mayBolus(.watch))
    }

    /// The Apple Watch has its own switch and layout: the Garmin's change neither, and it changes neither of theirs.
    @Test func theAppleWatchKeepsItsOwnSettings() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        s.appleWatchBolusEnabled = true
        s.appleWatchLayout.screens = ["glucose", "details"]
        s.appleWatchLayout.opensOn = "details"
        s.watchScreenOrder = ["clock", "glance"]
        s.watchPlotFloor = 50
        s.watchPlotCeiling = 250
        func settings(_ peer: RemotePeer) -> RemoteSettings {
            s.remoteSettings(for: peer, capabilities: .tslimX2, freshness: .standard)
        }
        #expect(settings(.appleWatch).access.bolusEnabled(from: .appleWatch))
        #expect(!settings(.watch).access.bolusEnabled(from: .garmin))
        #expect(settings(.appleWatch).preferences.screenOrder == ["glucose", "details"])
        #expect(settings(.appleWatch).preferences.defaultScreen == "details")
        #expect(settings(.appleWatch).preferences.glucosePlotFloorSmall == nil)
        #expect(settings(.watch).preferences.screenOrder == ["clock", "glance"])
    }

    /// The chart's own range is set one bound at a time, each through `cleaned`, as its settings page does.
    @Test func theAppleWatchChartTakesItsOwnRange() {
        var layout = AppleWatchLayout()
        layout.plotFloor = 50
        layout = layout.cleaned
        layout.plotCeiling = 250
        layout = layout.cleaned
        #expect(layout.plotFloor == 50 && layout.plotCeiling == 250)
        layout.plotFloor = nil
        layout = layout.cleaned
        layout.plotCeiling = nil
        #expect(layout.cleaned == AppleWatchLayout())
    }

    /// A stored layout from another version: what this one doesn't know goes, the clock among it, and there is always a
    /// screen to open on.
    @Test func anAppleWatchLayoutIsAlwaysUsable() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var stored = AppleWatchLayout()
        stored.screens = ["clock", "history", "history", "future"]
        stored.opensOn = "clock"
        stored.chartHours = [5]
        stored.plotFloor = 60
        AppSettings(defaults: defaults).appleWatchLayout = stored
        let read = AppSettings(defaults: defaults).appleWatchLayout
        #expect(read.screens == ["history"] && read.opensOn == "history")
        #expect(read.chartHours == AppSettings.watchChartRangeOptions)
    }

    /// The defaults a new install starts with: remotes can't bolus, no remote limit, complication names
    /// off, no auto-correction row, no Live Activity and no bolus from it.
    @Test func aNewInstallStartsWithTheSafeDefaults() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        #expect(!s.garminBolusEnabled)
        #expect(s.macsMayBolus.isEmpty)
        #expect(!s.appleWatchBolusEnabled)
        #expect(!s.remotesReadOnly && !s.phoneReadOnly)
        #expect(s.remoteBolusLimitUnits == nil)
        #expect(!s.complicationNames)
        #expect(!s.detailsOrder.contains("autoCorrection"))
        #expect(!s.liveActivityEnabled)
        #expect(!s.liveActivityBolusEnabled)
        #expect(s.freshness == FreshnessThresholds.standard)
        #expect(s.bolusIncrement == 0.05)
    }

    /// A stored value the app can't use reads as its default, never as a dose step it doesn't offer.
    @Test func unusableStoredValuesFallBack() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.01, forKey: AppSettings.Key.bolusIncrement.rawValue)
        defaults.set(-3.0, forKey: AppSettings.Key.remoteBolusLimitUnits.rawValue)
        defaults.set(["nonsense"], forKey: AppSettings.Key.detailsOrder.rawValue)
        defaults.set(7, forKey: AppSettings.Key.glucoseStaleMinutes.rawValue)
        let s = AppSettings(defaults: defaults)
        #expect(s.bolusIncrement == 0.05)
        #expect(s.remoteBolusLimitUnits == nil)
        #expect(s.detailsOrder == DetailsField.defaultIDs)
        #expect(s.glucoseStaleMinutes == 6)
    }
}

@MainActor
@Suite struct SharedSettingsTests {
    /// The watch's shared preferences are the phone's own settings: a change on the phone reaches the
    /// watch's config, and the windows the watch judges staleness by are the phone's.
    @Test func aPhoneChangeReachesTheWatchConfig() async throws {
        let phone = Phone()
        let model = await phone.launch()
        let before = try #require(model.watch?.config)
        #expect(before.carbStepGrams == 5)
        model.settings.carbIncrement = 10
        model.settings.bolusIncrement = 0.5
        model.settings.glucosePlotCeiling = 400
        model.settings.glucosePlotStyle = .line
        model.settings.glucoseStaleMinutes = 10
        model.settings.pumpStatusStaleMinutes = 30
        await phone.settle(model)
        let after = try #require(model.watch?.config)
        #expect(after.carbStepGrams == 10)
        #expect(after.unitsStepMilliunits == 500)
        #expect(after.plotCeilingMgdl == 400)
        #expect(after.plotStyle == .line)
        #expect(after.glucoseStaleMinutes == 10)
        #expect(after.pumpStatusStaleMinutes == 30)
        #expect(await model.session.freshness == model.settings.freshness)
        #expect(StatusSnapshotStore(defaults: phone.settings).load()?.freshness == model.settings.freshness)
        // The widgets draw in the phone's plot range too.
        #expect(StatusSnapshotStore(defaults: phone.settings).load()?.plotBounds.ceiling == 400)
        #expect(StatusSnapshotStore(defaults: phone.settings).load()?.plotStyle == .line)
        await model.shutdown()
    }

    @Test func watchPreferencesComeFromThePhoneSettings() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        s.carbIncrement = 15
        s.bolusIncrement = 1
        s.glucosePlotFloor = 50
        s.glucosePlotCeiling = 350
        s.complicationNames = true
        s.glucosePlotStyle = .line
        let p = s.watchPreferences
        #expect(p.carbIncrementGrams == 15)
        #expect(p.bolusIncrementUnits == 1)
        #expect(p.glucosePlotFloor == 50 && p.glucosePlotCeiling == 350)
        #expect(p.glucoseDisplayUnit == s.glucoseUnit.wireToken)
        #expect(p.complicationLabels)
        #expect(p.glucosePlotStyle == "line")
    }
}

@MainActor
@Suite struct ShareCredentialTests {
    /// Changing the Share account saves it at once; leaving the password blank keeps the saved one.
    @Test func aShareCredentialChangeIsSavedAndKeepsThePassword() async throws {
        let phone = Phone()
        let model = await phone.launch()
        await model.selectBackupSource(GlucoseSourceRegistry.shareID)
        #expect(model.backupSourceID == GlucoseSourceRegistry.shareID)
        try await model.saveShareAccount(username: "first@example.com", password: "secret-1", region: .us)
        #expect(
            phone.registry.account.credentials
                == ShareCredentials(username: "first@example.com", password: "secret-1", region: .us))
        try await model.saveShareAccount(username: "second@example.com", password: nil, region: .ous)
        #expect(
            phone.registry.account.credentials
                == ShareCredentials(username: "second@example.com", password: "secret-1", region: .ous))
        await model.selectBackupSource(nil)
        #expect(model.backupSourceID == nil)
        await model.shutdown()
    }
}

@MainActor
@Suite struct BackupSourceHeldOffTests {
    /// A source held off after repeated unclean starts stays held off when the settings screen opens: the
    /// screen picks the source already chosen, which restarts nothing and keeps the hold, and says until when.
    @Test func openingSettingsDoesntRestartAHeldOffSource() async throws {
        let phone = Phone()
        let until = phone.mock.clock.date.addingTimeInterval(30 * 60)
        phone.settings.set(GlucoseSourceRegistry.shareID, forKey: "cgm.selectedSource")
        let held = GlucoseSourceRecoveryState(
            uncleanStartCount: 3, lastUncleanStartAt: phone.mock.clock.date, disabledUntil: until)
        phone.settings.set(try JSONEncoder().encode(held), forKey: "cgm.recoveryState")
        let model = await phone.launch()
        #expect(model.backupSourceID == nil, "held off at launch")
        #expect(model.chosenBackupSourceID == GlucoseSourceRegistry.shareID)
        #expect(model.backupHeldOffUntil == until)
        await model.backupSourcePicked(model.chosenBackupSourceID)
        #expect(model.backupSourceID == nil, "not restarted")
        #expect(phone.registry.disabledUntil == until, "the hold is kept")
        // Still held: nothing starts.
        await model.resumeBackupSourceAfterHold()
        #expect(model.backupSourceID == nil)
        // Choosing another source is a new selection, which starts it.
        await model.backupSourcePicked(nil)
        await model.backupSourcePicked(GlucoseSourceRegistry.shareID)
        #expect(model.backupSourceID == GlucoseSourceRegistry.shareID)
        #expect(model.backupHeldOffUntil == nil)
        await model.shutdown()
    }

    /// The CGM test says a held-off source is paused, not that none is selected, and tests it once it runs.
    @Test func theCGMTestSaysWhyNothingRuns() async throws {
        let phone = Phone()
        phone.settings.set(GlucoseSourceRegistry.shareID, forKey: "cgm.selectedSource")
        let held = GlucoseSourceRecoveryState(
            uncleanStartCount: 3, lastUncleanStartAt: phone.mock.clock.date,
            disabledUntil: phone.mock.clock.date.addingTimeInterval(30 * 60))
        phone.settings.set(try JSONEncoder().encode(held), forKey: "cgm.recoveryState")
        let model = await phone.launch()
        let test = CgmTestCoordinator()
        model.connect(test)
        #expect(await test.probe() == nil)
        #expect(test.nothingRunning() == .paused)
        // The way out the message gives: none, then the source again.
        await model.backupSourcePicked(nil)
        #expect(test.nothingRunning() == .noneSelected)
        await model.backupSourcePicked(GlucoseSourceRegistry.shareID)
        #expect(await test.probe()?.id == GlucoseSourceRegistry.shareID)
        await model.shutdown()
    }

    /// The hold ends while the app keeps running: the next resume (the app becoming active, the settings
    /// screen opening) starts the chosen source, and the hold is gone.
    @Test func aHeldOffSourceStartsOnceItsHoldEnds() async throws {
        let phone = Phone()
        let until = phone.mock.clock.date.addingTimeInterval(10 * 60)
        phone.settings.set(GlucoseSourceRegistry.shareID, forKey: "cgm.selectedSource")
        let held = GlucoseSourceRecoveryState(
            uncleanStartCount: 3, lastUncleanStartAt: phone.mock.clock.date, disabledUntil: until)
        phone.settings.set(try JSONEncoder().encode(held), forKey: "cgm.recoveryState")
        let model = await phone.launch()
        #expect(model.backupSourceID == nil)
        phone.mock.clock.advance(by: 11 * 60)
        #expect(model.backupHeldOffUntil == nil)
        await model.resumeBackupSourceAfterHold()
        #expect(model.backupSourceID == GlucoseSourceRegistry.shareID)
        #expect(phone.registry.disabledUntil == nil)
        await model.shutdown()
    }

    /// The app becoming active while launch is still under way (its hold ended while the app wasn't
    /// running) starts nothing of its own: launch starts the one source, and no later start replaces it.
    @Test func aResumeDuringLaunchStartsNoSecondSource() async throws {
        let phone = Phone()
        phone.settings.set(GlucoseSourceRegistry.shareID, forKey: "cgm.selectedSource")
        let held = GlucoseSourceRecoveryState(
            uncleanStartCount: 3, lastUncleanStartAt: phone.mock.clock.date.addingTimeInterval(-3600),
            disabledUntil: phone.mock.clock.date.addingTimeInterval(-60))
        phone.settings.set(try JSONEncoder().encode(held), forKey: "cgm.recoveryState")
        let env = phone.mock.environment(
            directory: phone.directory, settings: phone.settings, paired: true, historyStoreURL: phone.historyURL,
            wipe: nil, notifications: phone.notifications, glucoseSources: phone.registry,
            watchTransport: phone.watch, watchClock: StoppedClock(), reloadWidgets: {}, liveActivity: nil)
        let model = AppModel(environment: env)
        await model.resumeBackupSourceAfterHold()
        #expect(model.backupSource == nil, "nothing starts before launch")
        let launching = Task { await model.launch(appActive: true) }
        await model.resumeBackupSourceAfterHold()
        await launching.value
        await phone.settle(model)
        let first = try #require(model.backupSource)
        await model.resumeBackupSourceAfterHold()
        await model.startBackupSource()
        #expect(model.backupSource === first, "still the one source")
        #expect(model.backupSourceID == GlucoseSourceRegistry.shareID)
        await model.shutdown()
    }
}
