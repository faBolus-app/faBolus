import PhoneApp
import PumpScript
import SwiftUI
import Testing
import faBolusCore

@testable import faBolus

/// Finding a setting, by its name or one it had before, and the small rules the settings pages keep.
@MainActor
@Suite(.serialized) struct SettingsStructureTests {
    /// Names from before the pages were rearranged still lead to the page that has the setting now.
    @Test func oldNamesStillFindTheirSetting() async {
        let model = await SnapshotFixture.model(profile: .mobi())
        let cases: [(String, AppPage)] = [
            ("read-only", .whereToBolus), ("IOB", .display), ("pills", .display),
            ("quick bolus", .buttonBolus), ("prime", .cartridge), ("plot ceiling", .display),
            ("freshness", .oldReadings), ("live activity", .lockScreen), ("auto-accept", .bolus),
            ("full reset", .deleteData), ("complications", .garmin), ("unit increment", .bolus),
            ("quiet mode", .alerts), ("missed meal", .missedMeal), ("cgm alerts", .lowAlerts), ("upload", .nightscout)
        ]
        for (query, page) in cases {
            #expect(SettingsSearch.results(query, model: model).contains { $0.page == page }, "\(query)")
        }
    }

    /// What people call things finds them, on either pump.
    @Test func everydayWordsFindTheSetting() async {
        let cases: [(String, AppPage)] = [
            ("silence", .alerts), ("stats", .display), ("average", .display), ("graph", .display),
            ("reservoir", .display), ("isf", .profiles), ("target", .profiles), ("report a problem", .help)
        ]
        for profile in [ScriptedPump.Profile.tslimX2(), .mobi()] {
            let model = await SnapshotFixture.model(profile: profile)
            for (query, page) in cases {
                #expect(SettingsSearch.results(query, model: model).contains { $0.page == page }, "\(query)")
            }
        }
        let mobi = await SnapshotFixture.model(profile: .mobi())
        #expect(SettingsSearch.results("site change", model: mobi).contains { $0.page == .cartridge })
        #expect(SettingsSearch.onThePump("site change", model: mobi).isEmpty)
    }

    /// A setting only the pump's own screen changes is named, not lost.
    @Test func aTslimIsToldWhatToChangeOnThePump() async {
        let model = await SnapshotFixture.model()
        #expect(SettingsSearch.onThePump("site change", model: model).map(\.page).contains(.cartridge))
        #expect(SettingsSearch.onThePump("max bolus", model: model).map(\.title) == ["Limits"])
        #expect(SettingsSearch.onThePump("quiet", model: model).isEmpty)
        let none = await SnapshotFixture.model(paired: false)
        #expect(SettingsSearch.onThePump("max bolus", model: none).isEmpty)
    }

    /// Every result is named for the page it opens, or is on the page its place ends with, so the three can't drift.
    @Test func everyResultNamesThePageItOpens() async throws {
        for profile in [ScriptedPump.Profile.tslimX2(), .mobi()] {
            let model = await SnapshotFixture.model(profile: profile)
            for entry in SettingsSearch.entries(model) {
                let title = try #require(Self.title(of: entry.page, model: model), "\(entry.title)")
                let place = entry.place.components(separatedBy: " › ").last
                #expect(entry.title == title || place == title, "\(entry.title), \(entry.place): \(title)")
            }
        }
    }

    /// The title `page` gives the navigation bar.
    private static func title(of page: AppPage, model: AppModel) -> String? {
        let host = UIHostingController(rootView: NavigationStack { AppPageView(page: page, model: model) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<20 {
            window.layoutIfNeeded()
            if let title = bar(in: window)?.topItem?.title, !title.isEmpty { return title }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return nil
    }

    private static func bar(in view: UIView) -> UINavigationBar? {
        if let bar = view as? UINavigationBar { return bar }
        return view.subviews.lazy.compactMap(bar(in:)).first
    }

    /// A setting's own name comes before pages that only mention it, and nothing is found for nothing.
    @Test func aNameComesBeforeAMention() {
        let entries = [
            SettingsSearch.Entry(title: "Alerts", place: "Settings", words: "bolus", page: .alerts),
            SettingsSearch.Entry(title: "Bolus", place: "Settings", page: .bolus)
        ]
        #expect(SettingsSearch.matches("bolus", in: entries).map(\.page) == [.bolus, .alerts])
        #expect(SettingsSearch.matches("bol", in: entries).map(\.page) == [.bolus, .alerts])
        #expect(SettingsSearch.matches("olus", in: entries).isEmpty)
        #expect(SettingsSearch.matches("  ", in: entries).isEmpty)
        #expect(SettingsSearch.matches("bolus nothing", in: entries).isEmpty)
    }

    /// Only what the pump offers is found: a t:slim's settings change on its own screen.
    @Test func aTslimFindsNoPumpControls() async {
        let model = await SnapshotFixture.model()
        let pages = Set(SettingsSearch.entries(model).map(\.page))
        for page in [AppPage.cartridge, .limits, .tempRate, .pumpSounds, .buttonBolus, .repeats] {
            #expect(!pages.contains(page), "\(page)")
        }
    }

    /// A page with nothing on it isn't offered: a t:slim with no watch has no other notices, a Mobi sets its clock.
    @Test func otherNoticesAreOfferedOnlyWithOneToSet() async {
        for (profile, offered) in [(ScriptedPump.Profile.tslimX2(), false), (.mobi(), true)] {
            let model = await SnapshotFixture.model(profile: profile)
            #expect(model.otherNotices.isEmpty != offered)
            #expect(SettingsSearch.entries(model).contains { $0.page == .otherNotices } == offered)
        }
    }

    /// The reminders named are the ones the chosen delay leaves.
    @Test func theDisconnectFooterFollowsTheDelay() {
        #expect(
            disconnectRemindersText(.immediately) == "Reminds you again 15 and 30 minutes after the pump disconnected.")
        #expect(disconnectRemindersText(.fifteenMinutes) == "Reminds you again 30 minutes after the pump disconnected.")
        #expect(disconnectRemindersText(.thirtyMinutes) == nil)
        #expect(disconnectRemindersText(.never) == "faBolus won’t tell you when it loses the pump.")
    }

    /// Quiet mode's end names the day only when the time alone could be taken for today's.
    @Test func quietsEndNamesTomorrowOnlyWhenItCouldBeMistaken() {
        let utc = TimeZone(identifier: "UTC")!
        let evening = Date(
            timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 86400) + 79200)
        #expect(!quietEndText(evening + 9 * 3600, now: evening, in: utc).contains("tomorrow"))
        #expect(quietEndText(evening + 9 * 3600, now: evening - 12 * 3600, in: utc).contains("tomorrow"))
        #expect(!quietEndText(evening, now: evening - 3600, in: utc).contains("tomorrow"))
    }

    /// Every page a link opens is on the tab that shows it.
    @Test func aLinkOpensItsOwnTab() {
        let navigation = AppNavigation()
        navigation.open(.cartridge)
        #expect(navigation.tab == .pump && navigation.pump == [.cartridge] && navigation.settings.isEmpty)
        navigation.open(.whereToBolus)
        #expect(navigation.tab == .settings && navigation.settings == [.whereToBolus])
        navigation.open(.openAlerts)
        #expect(navigation.tab == .home && navigation.home == [.openAlerts])
    }

    /// Choosing a value another slot has swaps the two; the last one stays.
    @Test func watchFaceValuesSwapAndKeepOne() {
        let three = ["iob", "reservoir", "battery"]
        #expect(WatchFaceValuesView.choosing("battery", for: 0, in: three) == ["battery", "reservoir", "iob"])
        #expect(WatchFaceValuesView.choosing("basal", for: 1, in: three) == ["iob", "basal", "battery"])
        #expect(WatchFaceValuesView.choosing(nil, for: 0, in: three) == ["reservoir", "battery"])
        #expect(WatchFaceValuesView.choosing(nil, for: 0, in: ["iob"]) == ["iob"])
        #expect(WatchFaceValuesView.choosing("basal", for: 2, in: ["iob"]) == ["iob", "basal"])
    }

    /// Stepping goes to the round numbers and stays in the range.
    @Test func steppingLandsOnRoundNumbers() {
        #expect(NumberField.stepped(103, 1, by: 5, in: 0...250) == 105)
        #expect(NumberField.stepped(103, -1, by: 5, in: 0...250) == 100)
        #expect(NumberField.stepped(100, -1, by: 5, in: 0...250) == 95)
        #expect(NumberField.stepped(250, 1, by: 5, in: 0...250) == 250)
        #expect(NumberField.stepped(62, -1, by: 5, in: 60...100) == 60)
        #expect(NumberField.stepped(60, -1, by: 5, in: 60...100) == 60)
    }

    /// One low can set off several alerts: all are listed, the most urgent first.
    @Test func theMostUrgentAlertIsFirst() {
        func alert(_ id: Int, _ kind: PumpAlertKind) -> PumpAlert { PumpAlert(id: id, kind: kind, title: "\(id)") }
        let list = [alert(0, .reminder), alert(51, .alert), alert(1, .cgmAlert), alert(3, .alarm)]
        #expect(PumpAlertsList.mostUrgentFirst(list).map(\.id) == [3, 1, 51, 0])
    }

    /// The pump's reports move the cartridge steps on, only from the step they follow.
    @Test func cartridgeStepsFollowThePump() {
        #expect(CartridgeStepsView.next(after: .preparing, .readyForCartridge) == .removeInstall)
        #expect(CartridgeStepsView.next(after: .detecting, .cartridgeDetected(percent: 60)) == nil)
        #expect(CartridgeStepsView.next(after: .detecting, .cartridgeDetected(percent: 100)) == .changed)
        #expect(CartridgeStepsView.next(after: .pressAndHold, .tubingFilling(true)) == .filling)
        #expect(CartridgeStepsView.next(after: .filling, .tubingFilling(false)) == .fillingStopped)
        // A button up before any press skips nothing.
        #expect(CartridgeStepsView.next(after: .pressAndHold, .tubingFilling(false)) == nil)
        #expect(CartridgeStepsView.next(after: .cannulaFilling, .cannulaFilled) == .finish)
        #expect(CartridgeStepsView.next(after: .cannulaAmount, .cannulaFilled) == nil)
    }

    /// A lost connection matters only while the pump is doing a step, not while the page waits for the user.
    @Test func onlyThePumpsOwnStepsAreCheckedAfterALostConnection() {
        let own: [CartridgeStepsView.Step] = [.preparing, .detecting, .pressAndHold, .filling, .cannulaFilling]
        let users: [CartridgeStepsView.Step] = [
            .stopInsulin, .disconnect, .removeInstall, .changed, .connectTubing, .fillingStopped, .cannulaAmount,
            .finish
        ]
        #expect(own.allSatisfy { CartridgeStepsView.pumpIsDoing($0) != nil })
        #expect(users.allSatisfy { CartridgeStepsView.pumpIsDoing($0) == nil })
    }
}
