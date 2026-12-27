import Foundation
import HistoryStore
import NightscoutUpload
import PumpScript
import TandemMessages
import Synchronization
import Testing
import faBolusCore

@testable import PhoneApp

/// A Nightscout in memory: a treatment replaces the one with its identifier, a reading the one at its time.
private final class Site: NightscoutAPI {
    struct State {
        var version = "15.0.9"
        var treatments: [String: [String: Any]] = [:]
        var readings: [Int: Int] = [:]
        var arrows: [Int: String] = [:]
        var statuses = 0
        var status: [String: Any] = [:]
        var profiles = 0
        var profile: [String: Any] = [:]
        var requests = 0
        var snoozes: Bool?
        var showsSensor: Bool?
        var failure: NightscoutFailure?
        /// Never answers, until the request is cancelled.
        var hangs = false
    }
    private let state = Mutex(State())
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    func read<Value: Sendable>(_ value: @Sendable (borrowing State) -> Value) -> Value { state.withLock { value($0) } }

    var insulin: Double { read { $0.treatments.values.reduce(0) { $0 + ($1["insulin"] as? Double ?? 0) } } }
    func count(_ type: String) -> Int { read { $0.treatments.values.count { $0["eventType"] as? String == type } } }

    func status() async throws(NightscoutFailure) -> SiteStatus {
        SiteStatus(version: read(\.version), snoozesAlarms: read(\.snoozes), showsSensor: read(\.showsSensor))
    }
    func isOpenToAnyone() async -> Bool? { false }

    func treatments(from start: Date, to end: Date) async throws(NightscoutFailure) -> [SiteTreatment] {
        if let failure = read(\.failure) { throw failure }
        let time = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return read { state in
            state.treatments.values.compactMap { item in
                guard let text = item["created_at"] as? String, let date = try? time.parse(text), date >= start,
                    date < end
                else { return nil }
                return SiteTreatment(
                    identifier: item["identifier"] as? String, eventType: item["eventType"] as? String ?? "",
                    date: date,
                    end: date.addingTimeInterval((item["duration"] as? Double ?? 0) * 60),
                    insulin: item["insulin"] as? Double ?? 0, carbs: item["carbs"] as? Double ?? 0,
                    isBasal: item["absolute"] != nil)
            }
        }
    }
    func readings(from start: Date, to end: Date) async throws(NightscoutFailure) -> [Date] {
        read { $0.readings.keys.map { Date(timeIntervalSince1970: Double($0) / 1000) } }.filter {
            $0 >= start && $0 < end
        }
    }
    /// Another app's bolus.
    func addForeign(_ units: Double, at date: Date) {
        let text = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        state.withLock {
            $0.treatments["other-\(text)"] = [
                "identifier": "other-\(text)", "eventType": "Meal Bolus", "insulin": units, "created_at": text
            ]
        }
    }

    func add(_ body: Data, to collection: NightscoutCollection) async throws(NightscoutFailure) {
        if read(\.hangs) {
            do { try await Task.sleep(for: .seconds(600)) } catch { throw .cancelled }
        }
        let failure = state.withLock { state -> NightscoutFailure? in
            let list = (try? JSONSerialization.jsonObject(with: body)) as? [[String: Any]] ?? []
            guard !list.isEmpty else { return nil }
            state.requests += 1
            if let failure = state.failure { return failure }
            for item in list {
                switch collection {
                case .treatments: state.treatments[item["identifier"] as? String ?? "none"] = item
                case .entries:
                    let date = item["date"] as? Int ?? 0
                    state.readings[date] = item["sgv"] as? Int
                    if let arrow = item["direction"] as? String { state.arrows[date] = arrow }
                case .devicestatus:
                    state.statuses += 1
                    state.status = item
                case .profile:
                    state.profiles += 1
                    state.profile = item
                }
            }
            return nil
        }
        if let failure { throw failure }
    }
}

/// The app sending the scripted pump's records to a site.
@MainActor
@Suite(.serialized) final class NightscoutModelTests {
    private var phone = Phone()
    private let site = Site()
    private let secrets = MemorySecretStore()
    /// How far the phone's zone is from the one the scripted pump's clock is set to, in seconds.
    private var zoneOffset = 0
    private var batteryReads = 0

    init() { setPumpClock() }

    private func setPumpClock() {
        let start = phone.mock.clock.date.timeIntervalSince(InsulinDeliveryProfile.pumpEpoch)
        phone.mock.pump.wallClockAtStart = UInt32(start)
    }
    private static let token = "fabolus-0123456789abcdef"

    private func launch(isMock: Bool = false) async -> AppModel {
        let zone = TimeZone(secondsFromGMT: zoneOffset) ?? .gmt
        return await phone.launch {
            $0.sessionConfiguration.timeZone = { zone }
            $0.isMock = isMock
            $0.nightscoutSecrets = secrets
            $0.makeNightscoutAPI = { [site] _, _ in site }
            $0.phoneBattery = { [weak self] in
                self?.batteryReads += 1
                return PhoneBattery(level: 0.5, isCharging: false)
            }
        }
    }

    /// A launched app whose first sync is done, connected to the site.
    private func connected() async -> AppModel {
        addGlucoseHistory(phone.mock.pump, count: 12)
        let model = await launch()
        #expect(await phone.until(model) { model.lastHistorySyncedAt != nil })
        await model.nightscout.connect(address: "site.example", token: Self.token)
        #expect(model.nightscout.connection?.site.host == "site.example" && model.nightscout.checking == .idle)
        return model
    }

    private func addBolus(_ units: Float, id: Int, secondsAgo: Double = 0) {
        let pump = phone.mock.pump
        _ = pump.appendHistory(
            typeId: 20, at: UInt32(Double(pump.wallClockAtStart) + phone.mock.clock.elapsed - secondsAgo),
            body: ScriptedPump.bolusCompletedBody(
                bolusId: id, completionStatus: 3, iob: 1, delivered: units, requested: units))
    }

    private func addRate(_ rate: Float, secondsAgo: Double = 0) {
        let pump = phone.mock.pump
        let bits = rate.bitPattern
        _ = pump.appendHistory(
            typeId: 3, at: UInt32(Double(pump.wallClockAtStart) + phone.mock.clock.elapsed - secondsAgo),
            body: (0..<4).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) } + [UInt8](repeating: 0, count: 12))
    }

    private func sync(_ model: AppModel) async {
        await phone.mock.syncHistory(model)
        await settled(model)
    }

    private func settled(_ model: AppModel) async {
        for _ in 0..<20 {
            await model.nightscout.task?.value
            await phone.settle(model, rounds: 20)
            if model.nightscout.task == nil { return }
        }
    }

    @Test func aReadingGoesWithTheArrowThePumpGaveIt() async throws {
        let model = await connected()
        model.nightscout.set(.glucose, on: true)
        let since = try #require(model.nightscout.choices.since[.glucose])
        // This pump raises no notices, so its next reading waits for the timed read.
        await phone.run(model, for: 180)
        #expect(await phone.until(model) { model.pump.glucose.map { $0.measuredAt > since } ?? false })
        let live = try #require(model.pump.glucose)
        #expect(live.value.trend == .flat)
        let at = live.measuredAt.timeIntervalSince(InsulinDeliveryProfile.pumpEpoch)
        _ = phone.mock.pump.appendHistory(
            typeId: 256, at: UInt32(at.rounded()), body: [UInt8](repeating: 0, count: 6) + le16(120))
        await sync(model)
        #expect(site.read { Array($0.readings.values) } == [120])
        #expect(site.read { Array($0.arrows.values) } == ["Flat"])
    }

    @Test func aSyncThatStopsFinishingIsNoted() async {
        let model = await launch()
        #expect(await phone.until(model) { model.lastHistorySyncedAt != nil && model.pumpConnectedAt != nil })
        func stalls() -> Int { model.events.text.count { $0.contains("history: STALLED") } }
        model.noteStalledHistory()
        #expect(stalls() == 0)
        // The session isn't run, so no sync is.
        phone.mock.clock.advance(by: AppModel.historyStall + 60)
        model.noteStalledHistory()
        model.noteStalledHistory()
        #expect(stalls() == 1 || model.events.text.last?.contains("1 more times") == true)
        // Just connected: the first sync is still to come.
        model.pumpConnectedAt = model.now
        let before = stalls()
        model.noteStalledHistory()
        #expect(stalls() == before)
        await model.shutdown()
    }

    /// What the diagnostics export says of the uploads and the syncs, after a restart too.
    @Test func theEventLogTellsHowUploadsWent() async throws {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        model.nightscout.set(.glucose, on: true)
        await phone.run(model, for: 60)
        addBolus(1.375, id: 7)
        addGlucoseHistory(phone.mock.pump, count: 1)
        site.set { $0.failure = .server(500) }
        await sync(model)
        site.set { $0.failure = nil }
        model.nightscout.tryAgain()
        await settled(model)
        await model.shutdown()

        let next = await launch()
        let text = await next.diagnostics()
        let log = try #require(text.components(separatedBy: "## Events of the last").last).split(separator: "\n")
        func has(_ parts: String...) -> Bool { log.contains { line in parts.allSatisfy { line.contains($0) } } }
        #expect(log.count { $0.contains("app: started") } == 2)
        #expect(has("nightscout: site connected") && has("nightscout: glucose turned on"))
        #expect(has("history: synced, ", "CGM reading"))
        #expect(has("FAILED 1 treatment: error 500", "still to send 1 treatment and", "next try in 60 s"))
        #expect(has("sent 1 treatment in"))
        #expect(!text.contains("site.example") && !text.contains(Self.token) && !text.contains("1.375"))
        await next.shutdown()
    }

    @Test func theBackupFillsInWhereThePumpHasNoReading() async throws {
        let model = await connected()
        model.nightscout.set(.glucose, on: true)
        model.nightscout.set(.backupGlucose, on: true)
        await phone.run(model, for: 60)
        func backup(_ mgdl: Int) async throws -> Date {
            let at = phone.mock.clock.date.addingTimeInterval(-10)
            let sample = try #require(GlucoseSample(mgdl: mgdl, date: at, trend: .down, sourceID: "dexcom-share"))
            await model.apply(GlucoseSourceState(latest: sample, history: [sample.reading], status: .connected))
            return at
        }
        // The pump has a reading of its own from about then.
        _ = try await backup(90)
        phone.mock.pump.glucose = nil
        await phone.run(model, for: 420)
        await settled(model)
        #expect(site.read(\.readings).isEmpty)

        let at = try await backup(70)
        await phone.run(model, for: 100)
        await settled(model)
        #expect(site.read(\.readings).isEmpty)
        await phone.run(model, for: 180)
        await settled(model)
        #expect(site.read { Array($0.readings.values) } == [70])
        #expect(site.read { Array($0.arrows.values) } == ["SingleDown"])

        // The pump's reading for that time turns up after all, and the next one with it.
        for (mgdl, seconds) in [(71, 40.0), (75, 340)] {
            let pumpTime = at.addingTimeInterval(seconds).timeIntervalSince(InsulinDeliveryProfile.pumpEpoch)
            _ = phone.mock.pump.appendHistory(
                typeId: 256, at: UInt32(pumpTime), body: [UInt8](repeating: 0, count: 6) + le16(mgdl))
        }
        await phone.run(model, for: 120)
        await sync(model)
        #expect(site.read { $0.readings.values.sorted() } == [70, 75])

        model.nightscout.set(.glucose, on: false)
        #expect(!model.nightscout.isOn(.backupGlucose))
    }

    /// With the pump away the app may be awake for one reading at a time, and the source keeps only its newest LOW.
    @Test func eachBackupLowGoesAtOnceWhileThePumpIsAway() async throws {
        let model = await connected()
        model.nightscout.set(.glucose, on: true)
        model.nightscout.set(.backupGlucose, on: true)
        await phone.run(model, for: 360)
        phone.mock.transport.pumpWalksAway()
        await phone.settle(model, rounds: 50)
        for i in 1...3 {
            phone.mock.clock.advance(by: 300)
            #expect(!model.pump.link.isConnected)
            // The second can't be sent, and has been replaced in the source by the time the site is back.
            site.set { $0.failure = i == 2 ? .offline : nil }
            await model.apply(
                GlucoseSourceState(latest: nil, status: .connected, belowRangeAt: phone.mock.clock.date))
            await settled(model)
            #expect(site.read(\.readings.count) == [1, 1, 3][i - 1])
        }
        #expect(site.read { $0.readings.values.allSatisfy { $0 == 39 } })
    }

    /// Disconnected while the upload under way was being stopped for the new token.
    @Test func disconnectingWhileATokenIsSavedStaysDisconnected() async {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        let connecting = Task { await model.nightscout.connect(address: "site.example", token: Self.token) }
        while model.nightscout.checking != .running { await Task.yield() }
        await model.nightscout.disconnect()
        await connecting.value
        #expect(model.nightscout.connection == nil && secrets.secret(for: "accessToken") == nil)
    }

    @Test func nothingIsSentUntilASwitchIsOnAndThenOnlyFromThen() async {
        let model = await connected()
        await phone.run(model, for: 60)
        #expect(site.read(\.requests) == 0)
        addBolus(1, id: 1)
        await sync(model)
        await phone.run(model, for: 30)
        model.nightscout.set(.bolusesAndCarbs, on: true)
        addBolus(2, id: 2, secondsAgo: -5)
        await sync(model)
        #expect(site.insulin == 2 && site.read(\.readings).isEmpty)
        // Nothing new, nothing sent.
        let requests = site.read(\.requests)
        await sync(model)
        #expect(site.read(\.requests) == requests)
        model.nightscout.set(.bolusesAndCarbs, on: false)
        addBolus(4, id: 3)
        await sync(model)
        #expect(site.insulin == 2)
    }

    // MARK: Filling in what was missed

    /// A glucose of 145 that came with a phone's bolus, 6 hours ago.
    private var phoneGlucose: (sequence: UInt32, pumpTime: UInt32) = (0, 0)

    /// A day of the pump's log: a new site 10 hours ago, 3 units 8 hours ago and 2 units 3 hours ago. A phone's glucose 6
    /// hours ago, and one of 98 typed on the pump 4 hours ago.
    private func addDay() {
        let pump = phone.mock.pump
        func at(_ hours: Double) -> UInt32 { pump.wallClockAtStart - UInt32(hours * 3600) }
        for quarter in (5...112).reversed() {
            let hours = Double(quarter) / 4
            _ = pump.appendHistory(typeId: 4000, at: at(hours), body: [])
            if hours == 10 { _ = pump.appendHistory(typeId: 61, at: at(hours), body: []) }
            func glucose(_ mgdl: Int, source: UInt8) -> [UInt8] {
                le16(mgdl) + [UInt8](repeating: 0, count: 11) + [source, 0, 0]
            }
            if hours == 6 {
                let sequence = pump.appendHistory(typeId: 16, at: at(hours), body: glucose(145, source: 1))
                phoneGlucose = (sequence, at(hours))
            }
            if hours == 4 { _ = pump.appendHistory(typeId: 16, at: at(hours), body: glucose(98, source: 0)) }
            for (id, units, when) in [(1, Float(3), 8.0), (2, 2, 3)] where when == hours {
                _ = pump.appendHistory(
                    typeId: 20, at: at(hours),
                    body: ScriptedPump.bolusCompletedBody(
                        bolusId: id, completionStatus: 3, iob: 1, delivered: units, requested: units))
            }
        }
    }

    /// Connected with a day in the pump's log and two switches turned on now, too late for any of it.
    private func connectedAfterADay() async -> AppModel {
        addDay()
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        model.nightscout.set(.statusAndChanges, on: true)
        await sync(model)
        #expect(site.insulin == 0 && site.count("Site Change") == 0)
        return model
    }

    private func plan(_ model: AppModel) async -> FillPlan? {
        for _ in 0..<10 {
            if case .ready(let plan) = model.nightscout.fill { return plan }
            await phone.run(model, for: 30)
            await model.nightscout.lookAtFill()
            await settled(model)
        }
        return nil
    }

    private var fillFolder: URL { phone.directory.appendingPathComponent(AppModel.fillFolderName) }
    private var keepsFillRecords: Bool { FileManager.default.fileExists(atPath: fillFolder.path) }

    /// What happened before its switch was on goes once the user has seen it, and nothing before.
    @Test func whatWasMissedIsShownThenSent() async throws {
        let model = await connectedAfterADay()
        let markers = model.bolusMarkers.count
        await model.nightscout.startFill(days: 1)
        let plan = try #require(await plan(model))
        #expect(plan.count([.bolus]) == 2 && plan.count([.equipment]) == 1 && plan.leftOut.isEmpty)
        #expect(site.insulin == 0 && site.count("Site Change") == 0 && keepsFillRecords)
        await model.nightscout.confirmFill()
        await settled(model)
        #expect(model.nightscout.fill == .done(sent: plan.items.count) && !model.nightscout.isFilling)
        #expect(site.insulin == 5 && site.count("Site Change") == 1)
        #expect(!keepsFillRecords && model.bolusMarkers.count == markers)
        // The regular upload goes on as before.
        addBolus(1, id: 3)
        await phone.run(model, for: 5)
        await sync(model)
        #expect(site.insulin == 6)
    }

    /// A phone's glucose was once kept here as a fingerstick. A fill goes by the pump's record, not by what was kept.
    @Test func aPhonesGlucoseKeptAsAFingerstickIsNotSent() async throws {
        let model = await connectedAfterADay()
        model.nightscout.set(.fingersticks, on: true)
        let store = try #require(model.historyStore), pump = try #require(await model.session.heldHistory?.pump)
        let record = PumpRecordID(pump: pump, sequence: phoneGlucose.sequence, pumpTime: phoneGlucose.pumpTime)
        let at = phone.mock.clock.date.addingTimeInterval(-phone.mock.clock.elapsed - 6 * 3600)
        try store.ingestPumpHistory(
            glucose: [], boluses: [], carbs: [],
            markers: [PumpMarker(date: at, kind: .fingerstick, mgdl: 145, record: record)], sourceID: "pump",
            glucosePriority: 50, recordedAt: .distantPast)
        let kept = try store.pumpRecords(in: at.addingTimeInterval(-60)...at.addingTimeInterval(60), sourceID: "pump")
        #expect(kept.markers.map(\.kind) == [.fingerstick])

        await model.nightscout.startFill(days: 1)
        #expect(try #require(await plan(model)).count([.check]) == 1)
        await model.nightscout.confirmFill()
        await settled(model)
        let checks = site.read { site in
            site.treatments.values.filter { $0["eventType"] as? String == "BG Check" }.compactMap {
                $0["glucose"] as? Int
            }
        }
        #expect(checks == [98])
    }

    /// Another source had the older bolus, and enters the newer one after the user looked: neither is doubled.
    @Test func anotherSourcesInsulinIsNeverDoubled() async throws {
        let model = await connectedAfterADay()
        let start = phone.mock.clock.date.addingTimeInterval(-phone.mock.clock.elapsed)
        site.addForeign(3, at: start.addingTimeInterval(-8 * 3600))
        await model.nightscout.startFill(days: 1)
        let plan = try #require(await plan(model))
        #expect(plan.count([.bolus]) == 1 && plan.leftOut.map(\.reason) == [.otherSource])
        site.addForeign(2, at: start.addingTimeInterval(-3 * 3600))
        await model.nightscout.confirmFill()
        await settled(model)
        #expect(model.nightscout.fill == .done(sent: 1) && site.insulin == 5 && site.count("Site Change") == 1)
    }

    /// Closed while it reads, and again after the yes with the site out of reach: it goes on, and asks nothing twice.
    @Test func itGoesOnAfterARelaunch() async throws {
        let model = await connectedAfterADay()
        await model.nightscout.startFill(days: 1)
        await model.shutdown()
        let second = await launch()
        #expect(second.nightscout.isFilling)
        #expect(try #require(await plan(second)).count([.bolus]) == 2)
        site.set { $0.failure = .offline }
        await second.nightscout.confirmFill()
        await settled(second)
        #expect(second.nightscout.isFilling && site.insulin == 0)
        await second.shutdown()
        site.set { $0.failure = nil }
        let third = await launch()
        await settled(third)
        await phone.run(third, for: 5)
        await sync(third)
        #expect(site.insulin == 5 && third.nightscout.fill == .done(sent: 3))
    }

    @Test func aSiteOutOfReachWaitsAndSaysWhy() async throws {
        let model = await connectedAfterADay()
        await model.nightscout.startFill(days: 1)
        _ = try #require(await plan(model))
        site.set { $0.failure = .timedOut }
        await model.nightscout.confirmFill()
        await settled(model)
        #expect(model.nightscout.fillTrouble == NightscoutFailure.timedOut.message)
        site.set { $0.failure = nil }
        model.nightscout.tryFillAgain()
        await settled(model)
        #expect(site.insulin == 5 && model.nightscout.fillTrouble == nil)
    }

    /// A switch turned off after the plan was shown takes its records out of it.
    @Test func aSwitchTurnedOffChangesThePlan() async throws {
        let model = await connectedAfterADay()
        await model.nightscout.startFill(days: 1)
        _ = try #require(await plan(model))
        model.nightscout.set(.bolusesAndCarbs, on: false)
        await settled(model)
        #expect(try #require(await plan(model)).items.map(\.kind) == [.equipment])
        await model.nightscout.confirmFill()
        await settled(model)
        #expect(site.insulin == 0 && site.count("Site Change") == 1)
    }

    @Test(arguments: [0, 1, 2, 3]) func cancellingForgetsAllOfIt(_ how: Int) async throws {
        let model = await connectedAfterADay()
        await model.nightscout.startFill(days: 1)
        if how > 0 { _ = try #require(await plan(model)) }
        switch how {
        case 2: await model.nightscout.disconnect()
        case 3: await phone.driving(model) { _ = await model.eraseHistory() }
        default: await model.nightscout.cancelFill()
        }
        #expect(model.nightscout.fill == nil && !keepsFillRecords)
        await phone.run(model, for: 120)
        await settled(model)
        #expect(await model.session.readBackStatus == nil && site.insulin == 0 && !keepsFillRecords)
    }

    @Test func nothingCanBeFilledWithNothingOn() async {
        let model = await connected()
        #expect(!model.nightscout.canFill)
        await model.nightscout.startFill(days: 1)
        #expect(model.nightscout.fill == nil)
        model.nightscout.set(.phone, on: true)
        #expect(!model.nightscout.canFill)
    }

    @Test func aRelaunchGoesOnWithoutSendingAnythingTwice() async {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        addBolus(2, id: 1, secondsAgo: -5)
        await sync(model)
        #expect(site.insulin == 2)
        let requests = site.read(\.requests)
        await model.shutdown()
        let again = await launch()
        #expect(again.nightscout.isOn(.bolusesAndCarbs))
        await phone.run(again, for: 5)
        await sync(again)
        #expect(site.insulin == 2 && site.read(\.requests) == requests)
    }

    @Test func statusAndProfileAreSent() async {
        let model = await connected()
        #expect(await phone.until(model) { model.pump.reservoirUnits != nil && model.pump.profile != nil })
        model.nightscout.set(.statusAndChanges, on: true)
        await settled(model)
        #expect(site.read(\.statuses) == 1 && site.read(\.profiles) == 0)
        model.nightscout.set(.profile, on: true)
        await settled(model)
        #expect(model.nightscout.profileProblem == nil && site.read(\.profiles) == 1)
        // The same profile isn't sent again, nor a status within five minutes.
        model.nightscout.set(.profile, on: false)
        model.nightscout.set(.profile, on: true)
        await settled(model)
        #expect(site.read(\.statuses) == 1 && site.read(\.profiles) == 1)
    }

    /// Each of the three goes only with its own switch, the transmitter's ID included, and the battery isn't even read
    /// without it.
    @Test func theSensorAndThePhonesBatteryGoOnlyWithTheirSwitches() async throws {
        // A Mobi names its sensor's type, and this one has a G6.
        phone = Phone(profile: .mobi())
        setPumpClock()
        let model = await connected()
        #expect(await phone.until(model) { model.pump.reservoirUnits != nil && model.pump.cgmDisplay != nil })
        func keys() -> Set<String> { site.read { Set($0.status.keys) } }
        model.nightscout.set(.statusAndChanges, on: true)
        await settled(model)
        #expect(keys().contains("pump") && keys().isDisjoint(with: ["xdripjs", "uploader"]) && batteryReads == 0)
        model.nightscout.set(.statusAndChanges, on: false)
        model.nightscout.set(.sensor, on: true)
        model.nightscout.set(.phone, on: true)
        await phone.run(model, for: 360)
        await settled(model)
        #expect(keys().isSuperset(of: ["xdripjs", "uploader"]) && !keys().contains("pump"))
        #expect(batteryReads > 0)
        func sent(_ key: String) -> String? {
            site.read { ($0.status["xdripjs"] as? [String: Any])?[key] as? String }
        }
        #expect(model.sensorDetails(now: phone.mock.clock.date).transmitterID == "8KX21P")
        #expect(sent("stateString") != nil && sent("txId") == nil)
        model.nightscout.set(.transmitterID, on: true)
        await phone.run(model, for: 360)
        await settled(model)
        #expect(sent("txId") == "8KX21P")
    }

    /// The profiles not in use and the settings no routine read brings: asked for once a day, only with their switch on and
    /// faBolus on the screen.
    @Test func theOtherSettingsAreReadOnceADay() async throws {
        phone = Phone(profile: .mobi())
        setPumpClock()
        phone.mock.pump.profiles = [
            ScriptedProfile(id: 1, name: "Weekday"), ScriptedProfile(id: 4, name: "Sick")
        ]
        let model = await connected()
        #expect(await phone.until(model) { model.pump.profile != nil })
        func asked() -> Int { phone.mock.pump.arrivals(of: RemindersRequest.self).count }
        func names() -> [String] { site.read { ($0.profile["store"] as? [String: Any])?.keys.sorted() ?? [] } }
        model.nightscout.set(.profile, on: true)
        await phone.run(model, for: 130)
        #expect(asked() == 0 && names() == ["Weekday"])

        await model.sceneChanged(active: false)
        model.nightscout.set(.settings, on: true)
        await phone.run(model, for: 130)
        #expect(asked() == 0)
        await model.sceneChanged(active: true)
        await phone.run(model, for: 130)
        await settled(model)
        #expect(asked() == 1 && names() == ["Sick", "Weekday"])
        #expect(site.read { ($0.profile["pumpSettings"] as? [String: Any])?["reminders"] != nil })

        // Not again the same day, nor after a launch, which sends no other profile.
        let sent = site.read(\.profiles)
        await phone.run(model, for: 300)
        await model.shutdown()
        let again = await launch()
        #expect(await phone.until(again) { again.pump.profile != nil })
        await phone.run(again, for: 130)
        await settled(again)
        #expect(asked() == 1 && site.read(\.profiles) == sent)
    }

    /// A pump that never gives a profile whole isn't asked for all of it every minute.
    @Test func settingsThatCannotBeReadAreAskedForSeldom() async throws {
        phone = Phone(profile: .mobi())
        setPumpClock()
        let model = await connected()
        #expect(await phone.until(model) { model.pump.profile != nil })
        model.nightscout.set(.profile, on: true)
        // More segments than a profile can have: the read ends there.
        let whole = phone.mock.pump.profiles
        phone.mock.pump.profiles.append(
            ScriptedProfile(id: 9, name: "Odd", segments: (0..<40).map { .init(startMinute: $0 * 30) }))
        model.nightscout.set(.settings, on: true)
        func asked() -> Int { phone.mock.pump.arrivals(of: RemindersRequest.self).count }
        await phone.run(model, for: 600)
        #expect(asked() == 1)
        phone.mock.pump.profiles = whole
        await phone.run(model, for: 1500)
        #expect(asked() == 2)
        await phone.run(model, for: 600)
        #expect(asked() == 2)
    }

    /// The pump still reports a time left, or none, for a sensor that was stopped.
    @Test(arguments: [0, 2]) func onlyARunningSensorHasTimeLeft(_ state: UInt8) async {
        phone = Phone(profile: .mobi())
        setPumpClock()
        phone.mock.pump.cgmSensorType = 3
        phone.mock.pump.cgmSessionState = state
        let model = await connected()
        #expect(await phone.until(model) { model.pump.cgmSession != nil })
        let details = model.sensorDetails(now: phone.mock.clock.date)
        #expect((details.timeLeft != nil) == (model.pump.cgmSessionRunning?.value == true))
        #expect((details.timeLeft != nil) == (state == 2))
    }

    /// A site connected before this was asked, then one whose owner changed its setting.
    @Test func openingThePageAsksTheSiteAgain() async {
        let model = await connected()
        #expect(model.nightscout.connection?.snoozesAlarms == nil)
        for answer in [true, false] {
            site.set { $0.snoozes = answer }
            await model.nightscout.lookAgain()
            #expect(model.nightscout.connection?.snoozesAlarms == answer)
        }
        for answer in [false, true] {
            site.set { $0.showsSensor = answer }
            await model.nightscout.lookAgain()
            #expect(model.nightscout.connection?.showsSensor == answer)
        }
        await model.nightscout.disconnect()
        await model.nightscout.lookAgain()
        #expect(model.nightscout.connection == nil)
    }

    @Test func aProfileWaitsWhileTheClocksDiffer() async {
        zoneOffset = 3 * 3600
        let model = await connected()
        #expect(await phone.until(model) { model.pump.profile != nil })
        model.nightscout.set(.profile, on: true)
        await settled(model)
        #expect(model.nightscout.profileProblem == .clocksDiffer && site.read(\.profiles) == 0)
    }

    /// Basal, a stop and the glucose with it, from the pump's log through the store to the site.
    @Test func basalAndAStopReachTheSite() async {
        let model = await connected()
        model.nightscout.set(.basal, on: true)
        addRate(0.8, secondsAgo: -1)
        await phone.run(model, for: 60)
        addRate(1.2)
        await sync(model)
        await phone.run(model, for: 5)
        await settled(model)
        #expect(site.count("Temp Basal") == 2)
        let rates = site.read { $0.treatments.values.compactMap { $0["absolute"] as? Double }.sorted() }
        #expect(rates == [0.8, 1.2])
    }

    /// The user gives up on a site that is still being checked.
    @Test func disconnectingDuringACheckConnectsNothing() async {
        let model = await launch()
        site.set { $0.hangs = true }
        let connecting = Task { await model.nightscout.connect(address: "site.example", token: Self.token) }
        #expect(await phone.until(model) { model.nightscout.checking == .running })
        await model.nightscout.disconnect()
        site.set { $0.hangs = false }
        connecting.cancel()
        await connecting.value
        #expect(model.nightscout.connection == nil && model.nightscout.checking == .idle)
    }

    @Test func aFailureWaitsLongerEachTimeAndLosesNothing() async {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        site.set { $0.failure = .offline }
        addBolus(2, id: 1, secondsAgo: -5)
        await sync(model)
        #expect(model.nightscout.problem == NightscoutFailure.offline.message && model.nightscout.report.waiting == 1)
        let requests = site.read(\.requests)
        model.nightscout.sync()
        await settled(model)
        #expect(site.read(\.requests) == requests)
        site.set { $0.failure = nil }
        model.nightscout.tryAgain()
        await settled(model)
        #expect(site.insulin == 2 && model.nightscout.problem == nil && model.nightscout.report.waiting == 0)
        #expect([1, 2, 3, 6, 50].map(NightscoutModel.wait(afterFailures:)) == [60, 120, 240, 1800, 1800])
    }

    @Test func aRefusedTokenStopsItEvenAfterARelaunchUntilOneIsSaved() async {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        site.set { $0.failure = .refused }
        addBolus(2, id: 1, secondsAgo: -5)
        await sync(model)
        let requests = site.read(\.requests)
        await model.shutdown()
        site.set { $0.failure = nil }
        let again = await launch()
        await sync(again)
        again.nightscout.tryAgain()
        await settled(again)
        #expect(site.read(\.requests) == requests && again.nightscout.problem != nil)
        await again.nightscout.connect(address: "https://site.example", token: Self.token)
        await settled(again)
        // The switch stayed on from when it was, so the bolus still goes.
        #expect(site.insulin == 2 && again.nightscout.problem == nil)
    }

    /// The upload has a task of its own: the pump is still read, and history still saved.
    @Test func aSiteThatNeverAnswersHoldsUpNothing() async {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        site.set { $0.hangs = true }
        addBolus(2, id: 1, secondsAgo: -5)
        await phone.mock.syncHistory(model)
        await phone.run(model, for: 5)
        #expect(model.nightscout.task != nil)
        let synced = model.lastHistorySyncedAt
        addBolus(1, id: 2)
        await phone.mock.syncHistory(model)
        #expect(model.lastHistorySyncedAt != synced)
        #expect(model.bolusMarkers.count == 2)
        // Disconnecting doesn't wait for the site either.
        await phone.driving(model) { await model.nightscout.disconnect() }
        #expect(model.nightscout.connection == nil && model.nightscout.task == nil)
    }

    @Test func disconnectingStopsAndForgets() async {
        let model = await connected()
        model.nightscout.set(.bolusesAndCarbs, on: true)
        let file = phone.directory.appendingPathComponent("nightscout-sent.json")
        addBolus(2, id: 1, secondsAgo: -5)
        await sync(model)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(model.historyRetention == NightscoutModel.window)
        await model.nightscout.disconnect()
        #expect(!FileManager.default.fileExists(atPath: file.path) && secrets.secret(for: "accessToken") == nil)
        #expect(model.historyRetention == AppModel.shortestHistory)
        addBolus(4, id: 2)
        await sync(model)
        #expect(site.insulin == 2)
    }

    @Test func aFullResetDisconnects() async {
        let model = await connected()
        await phone.driving(model) { _ = await model.fullReset(chargingPadWarned: true) }
        #expect(model.nightscout.connection == nil)
    }

    @Test func aBadAddressTokenOrVersionConnectsNothing() async {
        let model = await launch()
        func problem(_ address: String, _ token: String) async -> NightscoutModel.Checking {
            await model.nightscout.connect(address: address, token: token)
            return model.nightscout.checking
        }
        #expect(await problem("http://site.example", Self.token) == .failed("The address must start with https://."))
        #expect(await problem("site.example", "my api secret") == .failed(NightscoutToken.shapeMessage))
        site.set { $0.version = "15.0.6" }
        #expect(await problem("site.example", Self.token) == .failed(NightscoutFailure.tooOld("15.0.6").message))
        #expect(model.nightscout.connection == nil && site.read(\.requests) == 0)
    }

    @Test func theMockPumpNeverConnects() async {
        let model = await launch(isMock: true)
        await model.nightscout.connect(address: "site.example", token: Self.token)
        #expect(model.nightscout.connection == nil && model.nightscout.checking != .idle)
    }
}
