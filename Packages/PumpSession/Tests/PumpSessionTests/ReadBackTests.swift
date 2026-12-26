import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PumpSession

/// The pump's log read back to a date.
@MainActor
@Suite struct ReadBackTests {
    /// A record every five minutes for `hours`, the newest just before the session starts.
    private func rig(hours: Int, battery: Int = 80) -> Rig {
        Rig(configure: {
            $0.unsupportedReads = []
            $0.batteryPercent = battery
            for i in (0..<hours * 12).reversed() {
                _ = $0.appendHistory(typeId: 4000, at: $0.wallClockAtStart - UInt32(i * 300 + 10), body: [])
            }
        })
    }

    private func start(_ rig: Rig) async {
        await rig.startHeld()
        await rig.run(for: 90, step: 1)
    }

    private func back(_ rig: Rig, hours: Double) -> Date { rig.clock.date.addingTimeInterval(-hours * 3600) }

    private func read(_ rig: Rig) async -> [UInt32] {
        await rig.sink.readBack.flatMap { $0 }.map { HistoryLogParser.parse(record: $0).sequenceNum }
    }

    private func isDone(_ rig: Rig) async -> Bool {
        if case .done = await rig.session.readBackStatus { return true }
        return false
    }

    /// Far enough and hardly further, though the phone holds it all; and nothing of it is taken for new history.
    @Test func itReadsToTheDateAndNoFurther() async {
        let rig = rig(hours: 48)
        await start(rig)
        let batches = await rig.sink.batches.count, held = rig.store.load()?.coverage
        await rig.session.readBack(to: back(rig, hours: 12))
        await rig.run(for: 180, step: 1)
        #expect(await isDone(rig))
        let read = await read(rig), last = rig.pump.lastSequence!
        #expect(Set(read).count == read.count && read.max() == last)
        #expect(read.count >= 144 && read.count <= 144 + 30)
        #expect(Set(read) == Set(read.min()!...last))
        #expect(await rig.sink.batches.count == batches && rig.store.load()?.coverage == held)
        await rig.session.stopReadingBack()
        #expect(await rig.session.readBackStatus == nil && rig.store.load()?.readBack == nil)
    }

    /// Asked for with the whole log's copy, each gets its own.
    @Test func theCopyOfTheLogGoesOnBesideIt() async {
        let rig = rig(hours: 24)
        await start(rig)
        await rig.session.readWholeLogAgain()
        await rig.session.readBack(to: back(rig, hours: 6))
        await rig.run(for: 5 * 60, step: 1)
        #expect(await isDone(rig))
        #expect(await !rig.session.isReadingWholeLogAgain)
        #expect(await !rig.session.wholeLogLacksRecords)
        #expect(await read(rig).count < 24 * 12)
    }

    @Test func itStandsAsideForADoseAndGoesOnAfter() async {
        let rig = rig(hours: 24)
        await start(rig)
        let session = rig.session
        // A bolus begins as the first page is being kept.
        await rig.sink.setWhileKeeping { await session.setPreparingDose(1) }
        await rig.session.readBack(to: back(rig, hours: 20))
        await rig.run(for: 5, step: 0.5)
        #expect(await rig.sink.readBack.count == 1)
        let pages = rig.pump.arrivals(of: HistoryLogRequest.self).count
        await rig.run(for: 130, step: 1)
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).count == pages)
        #expect(await !isDone(rig))
        await rig.sink.setWhileKeeping {}
        await rig.session.setPreparingDose(0)
        await rig.run(for: 180, step: 1)
        #expect(await isDone(rig))
        let read = await read(rig)
        #expect(Set(read).count == read.count && read.count >= 240)
    }

    /// The link drops in the middle: what came isn't asked for again.
    @Test func itGoesOnAfterADrop() async {
        let rig = rig(hours: 24)
        await start(rig)
        rig.pump.nextAnswers[MessageKey(HistoryLogRequest.self)] = [.normal, .normal, .drop(acted: false)]
        await rig.session.readBack(to: back(rig, hours: 20))
        await rig.run(for: 5 * 60, step: 1)
        #expect(await isDone(rig))
        let read = await read(rig)
        #expect(Set(read).count == read.count && Set(read) == Set(read.min()!...read.max()!))
    }

    @Test func aLowBatteryHoldsIt() async {
        let rig = rig(hours: 24, battery: 20)
        await start(rig)
        await rig.session.readBack(to: back(rig, hours: 20))
        await rig.run(for: 5 * 60, step: 5)
        #expect(await rig.sink.readBack.isEmpty)
        #expect(await rig.session.readBackStatus == .reading(reached: nil, waitsForBattery: true))
        rig.pump.batteryPercent = 31
        await rig.run(for: 10 * 60, step: 5)
        #expect(await isDone(rig))
    }

    /// What couldn't be kept is asked for again.
    @Test func aPageThatCouldNotBeKeptIsReadAgain() async {
        let rig = rig(hours: 12)
        await start(rig)
        await rig.sink.setFail(true)
        await rig.session.readBack(to: back(rig, hours: 8))
        await rig.run(for: 90, step: 1)
        #expect(await !isDone(rig))
        await rig.sink.setFail(false)
        await rig.run(for: 180, step: 1)
        #expect(await isDone(rig))
        #expect(await read(rig).count >= 96)
    }

    /// Stopped and deleted while a page is being kept: that page goes too.
    @Test func aPageKeptAfterItWasStoppedIsDeleted() async {
        let rig = rig(hours: 12)
        await start(rig)
        let session = rig.session
        await rig.sink.setWhileKeeping { await session.stopReadingBack() }
        await rig.session.readBack(to: back(rig, hours: 8))
        await rig.run(for: 90, step: 1)
        #expect(await rig.sink.readBack.isEmpty)
        #expect(await rig.sink.drops == 1)
        #expect(await session.readBackStatus == nil)
    }

    /// Its clock was set back a day since: by the clock alone the read would stop a day early.
    @Test func aClockSetInBetweenIsCounted() async {
        let day: UInt32 = 86_400
        let rig = Rig(configure: {
            $0.unsupportedReads = []
            let now = $0.wallClockAtStart
            for i in (0..<96).reversed() where i > 12 {
                _ = $0.appendHistory(typeId: 4000, at: now + day - UInt32(i * 300 + 10), body: [])
            }
            _ = $0.appendHistory(typeId: 14, at: now - 3700, body: le32(100) + le32(99))
            for i in (0..<12).reversed() {
                _ = $0.appendHistory(typeId: 4000, at: now - UInt32(i * 300 + 10), body: [])
            }
        })
        await start(rig)
        await rig.session.readBack(to: back(rig, hours: 4))
        await rig.run(for: 180, step: 1)
        #expect(await isDone(rig))
        // Four hours, and not all eight.
        let count = await read(rig).count
        #expect(count >= 48 && count < 96)
    }
}

/// Placing what was read back.
@MainActor
@Suite struct PumpReadBackTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let pumpNow: UInt32 = 600_000_000
    private let pump: UInt32 = 1693

    /// A log written as time goes on, on a clock that is set now and then.
    @MainActor private struct Log {
        var records: [[UInt8]] = []
        /// The pump's clock when the log is read, less what it is moved by later.
        var ahead: Int64 = 0
        var sequence: UInt32 = 1
        let pumpNow: UInt32

        /// `minute` before the read is negative.
        mutating func add(_ typeId: Int, _ minute: Double, _ body: [UInt8] = []) {
            let at = UInt32(Int64(pumpNow) + ahead + Int64(minute * 60))
            records.append(ScriptedPump.record(typeId: typeId, pumpTime: at, sequence: sequence, body: body))
            sequence += 1
        }

        mutating func basal(_ from: Double, _ to: Double) {
            for minute in stride(from: from, to: to, by: 5) { add(4000, minute) }
        }

        mutating func bolus(_ id: Int, _ minute: Double, _ units: Float) {
            add(55, minute - 2, le16(id))
            add(
                20, minute,
                ScriptedPump.bolusCompletedBody(
                    bolusId: id, completionStatus: 3, iob: 0, delivered: units, requested: units))
        }

        /// The clock is moved, which the pump notes by its old clock or by the new one.
        mutating func set(_ minute: Double, by seconds: Int64, notedByNew: Bool) {
            let midnight: UInt32 = 40_000_000
            let after = UInt32(Int64(midnight) + seconds * 1000)
            if notedByNew { ahead += seconds }
            add(13, minute, le32(midnight) + le32(after))
            if !notedByNew { ahead += seconds }
        }
    }

    private func placed(_ log: Log, hasNewest: Bool = false, kept: [BolusDetail] = []) -> PumpReadBack {
        PumpReadBack(
            log.records.shuffled(), pump: pump, clock: PumpClockAnchor(pumpTime: pumpNow, phoneTime: now),
            hasNewest: hasNewest, kept: kept)
    }
    private func minutes(_ value: Double) -> Date { now.addingTimeInterval(value * 60) }

    @Test(arguments: [-3600, 3600, 25_200, -25_200, 90] as [Int64], [false, true])
    func eachRecordHasItsRealTimeHoweverTheClockWasSet(_ seconds: Int64, _ notedByNew: Bool) {
        var log = Log(pumpNow: pumpNow)
        // So that the clock ends up at `pumpNow` when it is read.
        log.ahead = -seconds
        log.basal(-600, -300)
        log.bolus(7, -290, 2)
        log.set(-280, by: seconds, notedByNew: notedByNew)
        log.basal(-275, -100)
        log.bolus(8, -95, 3)
        log.basal(-90, 0)
        let read = placed(log)
        #expect(!read.lostTrack && read.reaches == minutes(-600))
        #expect(read.records.boluses.map(\.date) == [minutes(-290), minutes(-95)])
        #expect(
            read.records.boluses.compactMap { $0.record.flatMap { read.begun[$0] } } == [minutes(-292), minutes(-97)])
        // By which clock it was written can't be told when the clock hardly moved.
        let set = read.records.markers.map { abs($0.date.timeIntervalSince(minutes(-280))) }
        #expect(set.count == 1 && set.allSatisfy { $0 <= (abs(seconds) < 300 ? 90 : 0) })
        #expect(read.ranges == [1...UInt32(log.records.count)] && read.all.count == log.records.count)
    }

    @Test func aClockSetTwiceIsUndoneTwice() {
        var log = Log(pumpNow: pumpNow)
        log.ahead = -3600 + 600
        log.basal(-600, -400)
        log.bolus(7, -395, 2)
        log.set(-390, by: 3600, notedByNew: false)
        log.basal(-385, -200)
        log.set(-195, by: -600, notedByNew: true)
        log.basal(-190, 0)
        let read = placed(log)
        #expect(!read.lostTrack && read.records.boluses.map(\.date) == [minutes(-395)])
    }

    /// From 23:30 to 00:30, which takes a record of the time and one of the date.
    @Test(arguments: [0, 3600, -82_800], [0, 3600, -82_800] as [Int64])
    func aClockSetAcrossMidnightIsUndone(_ timeAhead: Int64, _ dateAhead: Int64) {
        var log = Log(pumpNow: pumpNow)
        log.ahead = -3600
        log.basal(-600, -300)
        log.bolus(7, -295, 2)
        // By the old clock, by the new one, or with the time set and not yet the date.
        log.ahead = -3600 + timeAhead
        log.add(13, -290, le32(84_600_000) + le32(1_800_000))
        log.ahead = -3600 + dateAhead
        log.add(14, -290, le32(5000) + le32(5001))
        log.ahead = 0
        log.basal(-285, 0)
        let read = placed(log)
        #expect(!read.lostTrack && read.reaches == minutes(-600))
        #expect(read.records.boluses.map(\.date) == [minutes(-295)])
    }

    /// The pump had nothing to write for a while.
    @Test func anOldNewestRecordIsNoHole() {
        var log = Log(pumpNow: pumpNow)
        log.basal(-600, -20)
        #expect(placed(log).lostTrack)
        #expect(!placed(log, hasNewest: true).lostTrack && placed(log, hasNewest: true).reaches == minutes(-600))
    }

    /// The record of the clock being set never came: nothing from before it can be placed.
    @Test(arguments: [-3600, 3600] as [Int64]) func aClockSetInAHoleLosesWhatIsOlder(_ seconds: Int64) {
        var log = Log(pumpNow: pumpNow)
        log.ahead = -seconds
        log.basal(-600, -300)
        log.bolus(7, -295, 2)
        log.set(-290, by: seconds, notedByNew: false)
        log.basal(-285, 0)
        log.records.removeAll { $0[0] == 13 }
        let read = placed(log)
        #expect(read.lostTrack && read.records.boluses.isEmpty && read.reaches == minutes(-285))
        #expect(read.all.count == log.records.count)
    }

    /// The same at the very end of the log.
    @Test func newestRecordsThatNeverCameLoseAllOfIt() {
        var log = Log(pumpNow: pumpNow)
        log.basal(-600, 0)
        log.records.removeLast(12)
        let read = placed(log)
        #expect(read.lostTrack && read.reaches == nil && read.ranges.isEmpty && read.records == PumpRecords())
    }

    /// Hours without a record: the pump was off, and its clock may be another since.
    @Test func aLongSilenceLosesWhatIsOlder() {
        var log = Log(pumpNow: pumpNow)
        log.basal(-1440, -1000)
        log.basal(-300, 0)
        #expect(placed(log).lostTrack && placed(log).reaches == minutes(-300))
    }

    /// A small hole is only a hole.
    @Test func aSmallHoleIsPassed() {
        var log = Log(pumpNow: pumpNow)
        log.basal(-600, 0)
        log.records.remove(at: 50)
        let read = placed(log)
        #expect(!read.lostTrack && read.ranges == [1...50, 52...UInt32(log.records.count + 1)])
    }

    /// Of two pumps that number boluses alike, only this one's typed glucose counts.
    @Test func whatWasKeptOfAnotherPumpIsntTaken() {
        var log = Log(pumpNow: pumpNow)
        log.bolus(7, -8, 2)
        log.basal(-5, 0)
        func kept(_ serial: UInt32) -> BolusDetail {
            BolusDetail(
                bolusId: 7, automatic: true,
                phoneCalculation: BolusCalculation(glucose: 140, glucoseTyped: true, pump: serial))
        }
        #expect(placed(log, kept: [kept(pump)]).records.boluses.first?.detail?.phoneCalculation?.glucoseTyped == true)
        #expect(placed(log, kept: [kept(pump)]).records.boluses.first?.detail?.automatic == nil)
        #expect(placed(log, kept: [kept(2222)]).records.boluses.first?.detail == nil)
    }

    /// With nothing about its start, a bolus may have begun as early as one can.
    @Test func aBolusWithNoRecordOfItsStart() {
        var log = Log(pumpNow: pumpNow)
        log.bolus(7, -30, 2)
        log.basal(-25, 0)
        log.records.removeFirst()
        let read = placed(log)
        #expect(read.records.boluses.first?.record.flatMap { read.begun[$0] } == minutes(-50))
    }

    @Test func theRecordOfItComesBackAsSaved() throws {
        var record = PumpSessionRecord()
        record.readBack = LogReadBack(to: now)
        record.readBack?.done = .init(
            clock: PumpClockAnchor(pumpTime: pumpNow, phoneTime: now), hasNewest: true)
        let back = try JSONDecoder().decode(PumpSessionRecord.self, from: JSONEncoder().encode(record))
        #expect(back.readBack == record.readBack)
    }
}
