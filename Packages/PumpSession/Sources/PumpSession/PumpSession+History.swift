import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// One history page being received: the records arrive as stream frames after the request's ack.
struct PageCollector {
    let id: UInt64
    let range: ClosedRange<UInt32>
    var records: [UInt32: [UInt8]] = [:]
    /// The page's clocks start when its request goes out: one waiting in the queue (behind a delivery or a
    /// request the pump is slow to answer) hasn't been asked for yet, so it can't have gone quiet.
    var sent = false
    var startedAt: Uptime
    var lastFrameAt: Uptime
    let continuation: CheckedContinuation<[[UInt8]]?, Never>

    var isComplete: Bool { records.count == range.count }
}

/// What a bounded history search found about one bolus.
enum HistorySearchResult: Equatable {
    /// History records its completion, with the amount.
    case completed(HistoryBolus)
    /// The pump reports the bolus active.
    case delivering
    /// A record names the bolus, but it hasn't completed.
    case present
    /// The search reached back past the bolus's acceptance with every record received, no record names
    /// it, the pump's clock wasn't changed in between, and the pump isn't delivering it: it never started.
    case absent
    /// None of the above could be shown.
    case inconclusive
}

/// Which of the paired pump's records the phone holds.
public struct HeldHistory: Sendable, Hashable {
    /// The pump's serial number.
    public let pump: UInt32
    /// Sequence numbers: sorted, with neither overlaps nor neighbours.
    public let ranges: [ClosedRange<UInt32>]
    /// When the log was last read to its end.
    public let syncedAt: Date
}

extension PumpSession {
    /// `nil` before the first sync has finished, or with no pump paired.
    public var heldHistory: HeldHistory? {
        guard let pump = record.pairing?.trustedSerial, let at = record.lastHistorySync else { return nil }
        // Never what wasn't saved: a basal rate would seem to have gone on through the records missing.
        let coverage = savedHistory.map { record.coverage.through($0.last) } ?? record.coverage
        return HeldHistory(pump: pump, ranges: coverage.ranges, syncedAt: at)
    }

    // MARK: - One history operation at a time

    /// Sync and searches share the history stream, so they take turns. Other history jobs go before a
    /// waiting sync: a sync steps aside for them, and another sync would only start over what it did.
    func acquireHistory(sync: Bool = false) async {
        guard historyBusy else {
            historyBusy = true
            return
        }
        await withCheckedContinuation { historyWaiters.append((sync, $0)) }
    }

    /// Whether a history job other than a sync is waiting for the stream.
    var historyJobWaiting: Bool { historyWaiters.contains { !$0.sync } }

    /// A sync's history pages can't be read now: this pump hasn't answered a page request yet, and while a bolus
    /// is followed no untested request goes out (`nextJobIndex`), a sync's included. A sync that asked for a page
    /// would hold the stream, and every job waiting behind it (a search settling a bolus), until the bolus ends,
    /// and an extended bolus's later part runs for hours.
    var historyPagesHeld: Bool { followingBolus && isUntested(HistoryLogRequest(startLog: 0, numberOfLogs: 1)) }

    func releaseHistory() {
        guard !historyWaiters.isEmpty else {
            historyBusy = false
            return
        }
        let next = historyWaiters.firstIndex { !$0.sync } ?? historyWaiters.startIndex
        historyWaiters.remove(at: next).continuation.resume()
    }

    // MARK: - Pages

    /// Asks for the `count` records up to `top` and collects the stream frames that answer it. Returns the
    /// records in sequence order when every one arrived, or what arrived once frames stopped for
    /// `historyPageQuiet`; nil when the request wasn't answered or the link dropped.
    ///
    /// The request names the page's newest record, and the pump streams from it down, newest first, as a pump
    /// answered when captured.
    /// - Parameter deadline: how long the pump has to answer the request, when not `requestDeadline`.
    func fetchPage(top: UInt32, count: Int, priority: Priority, deadline: TimeInterval? = nil) async -> [[UInt8]]? {
        precondition((1...255).contains(count) && UInt64(count) <= UInt64(top) + 1)
        let id = nextJobID
        nextJobID += 1
        pageLostToADrop = false
        pageWithdrawn = false
        return await withCheckedContinuation { continuation in
            let now = uptime()
            page = PageCollector(
                id: id, range: (top - UInt32(count - 1))...top, startedAt: now, lastFrameAt: now,
                continuation: continuation)
            Task {
                let result = await self.exchange(
                    HistoryLogRequest(startLog: top, numberOfLogs: count), priority: priority, deadline: deadline)
                self.pageRequestAnswered(id, result)
            }
        }
    }

    private func pageRequestAnswered(_ id: UInt64, _ result: RequestResult) {
        guard let page, page.id == id else { return }
        if case .reply(let reply) = result, let ack = reply.message as? HistoryLogResponse, ack.status == 0 { return }
        if result.lostToADrop { pageLostToADrop = true }
        finishPage(nil)
    }

    func historyFrame(_ frame: HistoryLogStreamResponse) {
        guard var collector = page, frame.isValid else { return }
        for record in frame.records {
            let seq = UInt32(record[6]) | UInt32(record[7]) << 8 | UInt32(record[8]) << 16 | UInt32(record[9]) << 24
            if collector.range.contains(seq) { collector.records[seq] = record }
        }
        collector.lastFrameAt = uptime()
        page = collector
        if collector.isComplete { finishPage(collector.records.keys.sorted().compactMap { collector.records[$0] }) }
    }

    func pageRequestSent() {
        guard var collector = page, !collector.sent else { return }
        let now = uptime()
        collector.sent = true
        collector.startedAt = now
        collector.lastFrameAt = now
        page = collector
    }

    private func finishPage(_ records: [[UInt8]]?) {
        guard let collector = page else { return }
        page = nil
        collector.continuation.resume(returning: records)
    }

    func historyTick(now: Uptime) {
        withdrawHeldSyncPage()
        guard let collector = page, collector.sent else { return }
        let quiet = now.timeIntervalSince(collector.lastFrameAt)
        let open = now.timeIntervalSince(collector.startedAt)
        if quiet >= config.historyPageQuiet || open >= config.historyPageLimit {
            finishPage(collector.records.keys.sorted().compactMap { collector.records[$0] })
        }
    }

    /// A sync's page request still queued when a bolus came to be followed (it waited behind the delivery) is held
    /// from then on (`historyPagesHeld`). It's withdrawn, so the sync steps aside rather than hold the stream, and a
    /// search settling a bolus behind it, until the bolus followed ends.
    func withdrawHeldSyncPage() {
        guard historyPagesHeld,
            let i = queue.firstIndex(where: { $0.priority == .history && $0.message is HistoryLogRequest })
        else { return }
        pageWithdrawn = true
        queue.remove(at: i).continuation?.resume(returning: .notSent(.cancelled))
    }

    func historyLinkDropped() {
        finishPage(nil)
        if case .syncing = historySync { setHistorySync(.paused) }
    }

    /// Whether background history syncs are paused for the pump's battery. The sync stays due, so it runs
    /// as soon as the app is in the foreground or the battery recovers.
    /// A reading too old to show (or none) pauses nothing: a sync costs battery, never safety.
    func historyPausedForBattery() -> Bool {
        guard let percent = state.batteryIfFresh(thresholds: freshness, now: clock())?.percent else {
            batteryLow = false
            return false
        }
        if percent <= config.lowBatteryPauseAt {
            batteryLow = true
        } else if percent > config.lowBatteryResumeAbove {
            batteryLow = false
        }
        return batteryLow && !appActive
    }

    func setHistorySync(_ next: HistorySyncState) {
        guard next != historySync else { return }
        historySync = next
        emit(.historySync(next))
    }

    // MARK: - Sync

    /// Fetches the history records the phone doesn't hold yet: `historySyncBatch` records a
    /// request, each from the newest record still missing down, until every record of the pump's log has
    /// been asked for. A gap the pump didn't fill is asked for again by the next sync. A batch is written
    /// to the history store before it is credited as held, so records the store didn't keep are fetched
    /// again next time; a drop leaves the sync paused, and the next one picks up where the coverage ends.
    /// A sync asked for during another runs after it.
    public func syncHistory() async {
        // Only from the pump the pairing trusts. A new pairing is trusted at the end of `ready()`, after it
        // has emptied the logbook under the history lock, so a sync asked for meanwhile ("Sync history
        // now") can't hold that lock while `ready()` waits on it with the link's events stalled behind it.
        // One that can't run doesn't move the next one back.
        guard state.link.isConnected, identity != nil, identityTrusted else { return }
        await acquireHistory(sync: true)
        // Set once its turn comes: a sync that stepped aside for another history job asked for one now.
        due[.history] = uptime().addingTimeInterval(config.historySyncInterval)
        wholeLogTurn = nil
        await runHistorySync()
        releaseHistory()
        if wholeLogTurn != nil { Task { await self.readOnInWholeLog() } }
    }

    private func runHistorySync() async {
        // The pump may have gone, or changed, while the sync waited for its turn.
        guard state.link.isConnected, identity != nil, identityTrusted else { return }
        setHistorySync(.syncing)
        guard var status = await readHistoryStatus()?.status else { return }
        // No record is placed against a clock that a write may have moved, or one never read.
        if anchor == nil || pumpClockUnsure { _ = await exchange(TimeSinceResetRequest(), priority: .history) }
        guard anchor != nil, !pumpClockUnsure else { return historyReadFailed(lostToADrop: false) }
        // What this sync has asked for, held or not: a record the pump didn't send, or one dated in the
        // future, is asked for again by the next sync, not over and over by this one.
        var asked = record.coverage
        // A request answered with no record at all: the sync doesn't count as done.
        var unanswered = false
        // Whether this sync saved any record: only then can a search learn something the last one didn't.
        var saved = false
        while status.numEntries > 0, status.lastSequenceNum >= status.firstSequenceNum,
            let window = asked.missing(first: status.firstSequenceNum, last: status.lastSequenceNum).last
        {
            // The pause is checked between batches: a sync under way stops at the next request. So does one
            // with another history job waiting, such as a search settling a bolus: it continues after it. So
            // does one whose page request would be held while a bolus is followed: it continues once that ends.
            if historyPausedForBattery() || historyJobWaiting || historyPagesHeld {
                setHistorySync(.paused)
                due[.history] = uptime()
                return
            }
            let top = window.upperBound
            let count = Int(min(pageCount(config.historySyncBatch), UInt64(top - window.lowerBound) + 1))
            let start = top - UInt32(count - 1)
            guard let records = await fetchPage(top: top, count: count, priority: .history) else {
                // Withdrawn while a bolus is followed (`withdrawHeldSyncPage`): no failure, it continues after.
                if pageWithdrawn {
                    setHistorySync(.paused)
                    due[.history] = uptime()
                    return
                }
                historyReadFailed(lostToADrop: pageLostToADrop)
                return
            }
            // A request answered with no record at all: the rest of its window is left to a later sync, so a
            // pump that isn't sending this part of its log costs one quiet wait, not one a batch. It stays
            // missing, and this sync doesn't end as synced.
            asked = asked.inserting(records.isEmpty ? window : start...top)
            if records.isEmpty {
                unanswered = true
                continue
            }
            guard let anchor else {
                setHistorySync(.error("The pump's clock couldn't be read."))
                return
            }
            let batch = HistoryProjection.batch(
                records, anchor: anchor, now: clock(), pump: record.pairing?.trustedSerial)
            notificationRecordsSeen(newest: batch.notificationChangedAt)
            if let historySink, !batch.isEmpty {
                do { try await historySink.record(batch) } catch {
                    setHistorySync(.error("History couldn't be saved on this phone."))
                    return
                }
            }
            saved = true
            addEvents(batch.events)
            if let edited = batch.profileEditedAt { profileEditLogged(at: edited) }
            await settleUnknownOutcomes(from: batch.completedBoluses)
            record.coverage = runs(of: batch.sequences, in: start...top).reduce(record.coverage) { $0.inserting($1) }
            saveRecord()
            // A notice asked for a sync: the pump's log is read again, so records it added come next, newest
            // first.
            if let at = due[.history], at <= uptime() {
                due[.history] = uptime().addingTimeInterval(config.historySyncInterval)
                guard let next = await readHistoryStatus() else { return }
                if next.restarted { asked = record.coverage }
                status = next.status
            }
        }
        // A window the pump answered with no record is asked again soon, a few times; the sync doesn't count
        // as done meanwhile, so the last one's time stands. After that the sync finishes with the window
        // still missing (it was never credited as held, so the next routine sync asks for it again), and the
        // search for unknown outcomes that follows a sync still runs. The retries are spent once a connection
        // until a sync gets an answer to every request: a part of the log the pump never sends costs each
        // routine sync one quiet wait, not four syncs. An empty answer never shows a bolus absent: only a
        // search that received every record can.
        if unanswered, emptySyncRetries < config.historyEmptyRetries {
            emptySyncRetries += 1
            setHistorySync(.idle(lastSynced: record.lastHistorySync))
            due[.history] = uptime().addingTimeInterval(config.historyEmptyRetryAfter)
            return
        }
        if !unanswered { emptySyncRetries = 0 }
        finishSync(savedRecords: saved)
        if record.wholeLog != nil || record.readBack?.isReading == true { wholeLogTurn = status }
    }

    /// The pump's log holds a notification raised, cleared, acknowledged or dismissed on this connection: its
    /// alert lists are read again now. Whether the pump raises a notice when a notification clears is
    /// unconfirmed (`docs/ASSUMPTIONS.md`), and alerts are on no timer, so without this a clear on the
    /// pump could stay on the phone, the watch and the Live Activity until the next notice. The log is synced
    /// every minute anyway, so this costs no exchange unless such a record came. One from before this
    /// connection is already in the lists read on connecting; the allowance covers the pump's clock and the
    /// phone's disagreeing by a little.
    func notificationRecordsSeen(newest: Date?) {
        guard let newest, let connectedAt else { return }
        let connectedOnClock = clock().addingTimeInterval(-uptime().timeIntervalSince(connectedAt))
        guard newest >= connectedOnClock.addingTimeInterval(-Self.notificationRecordAllowance) else { return }
        let now = uptime()
        if due[.alerts].map({ $0 > now }) ?? true { due[.alerts] = now }
    }

    /// How much older than the connection a notification record may be and still have the alerts read again.
    static let notificationRecordAllowance: TimeInterval = 2 * 60

    /// A read the sync needed failed. A drop pauses the sync, and the next connection carries on: the failed
    /// request can come back before the session hears of the drop, so its own result says so too.
    func historyReadFailed(lostToADrop: Bool) {
        let dropped = lostToADrop || !state.link.isConnected
        setHistorySync(dropped ? .paused : .error("The pump's history couldn't be read."))
    }

    /// Reads the pump's log bounds. When the log restarted, what the phone holds names records the pump no
    /// longer has, so it goes, and the log is fetched again.
    private func readHistoryStatus() async -> (status: HistoryLogStatusResponse, restarted: Bool)? {
        let result = await exchange(HistoryLogStatusRequest(), priority: .history)
        guard case .reply(let reply) = result, let status = reply.message as? HistoryLogStatusResponse else {
            historyReadFailed(lostToADrop: result.lostToADrop)
            return nil
        }
        guard status.numEntries > 0, status.lastSequenceNum >= status.firstSequenceNum else { return (status, false) }
        guard await historyRestarted(status) else {
            giveUpUnsavedHistory()
            return (status, false)
        }
        savedHistory = nil
        record.coverage = HistoryCoverage()
        // Its copy goes on with the new log.
        if record.wholeLog != nil { record.wholeLog = WholeLogRead() }
        // What was read back is numbered like the new log, which holds none of it.
        record.readBack = nil
        olderReadGeneration[.back, default: 0] += 1
        saveRecord()
        await dropLogbook()
        return (status, true)
    }

    /// Whether the pump's log restarted: its newest record is older than one the phone holds. The unknown
    /// boluses then are from before the restart, and the new log can't show they never started, so they
    /// are marked to stay unknown until the pump confirms them.
    func historyRestarted(_ status: HistoryLogStatusResponse) async -> Bool {
        guard let heldTop = record.coverage.ranges.last?.upperBound, status.lastSequenceNum < heldTop else {
            return false
        }
        let newest = status.lastSequenceNum
        sessionLog.notice("history restarted at \(newest, privacy: .public), held \(heldTop, privacy: .public)")
        AppErrors.note("the pump's log started over, so its history is read again")
        // Every unknown bolus now is from before the restart, those from an earlier one included.
        record.beforeHistoryRestart = Set(await ledger.ledger.unknownOutcomes.map(\.key))
        saveRecord()
        return true
    }

    /// The runs of consecutive sequence numbers in `range` that `sequences` holds.
    private func runs(of sequences: Set<UInt32>, in range: ClosedRange<UInt32>) -> [ClosedRange<UInt32>] {
        var runs: [ClosedRange<UInt32>] = []
        var runStart: UInt32?
        for seq in range {
            if sequences.contains(seq) {
                if runStart == nil { runStart = seq }
            } else if let first = runStart {
                runs.append(first...(seq - 1))
                runStart = nil
            }
        }
        if let first = runStart { runs.append(first...range.upperBound) }
        return runs
    }

    /// Records a history request asks for, within its one-byte count.
    func pageCount(_ configured: Int) -> UInt64 { UInt64(min(max(configured, 1), 255)) }

    private func finishSync(savedRecords: Bool) {
        let now = clock()
        record.lastHistorySync = now
        saveRecord()
        setHistorySync(.idle(lastSynced: now))
        // New history may settle an unknown outcome: a search can now show a bolus absent that the last one
        // couldn't. With nothing new it would read the same log again, spending one of the searches a
        // connection and an entry are allowed (routine syncs run every minute); the searches' own interval
        // still runs. A completed bolus a sync saved has already settled its outcome, with no search.
        if savedRecords { scheduleReconcile(at: uptime()) }
    }

    // MARK: - Logbook

    /// How many logbook events the session keeps, newest first.
    static let logbookLimit = 500

    /// The logbook saved by earlier launches, under anything this launch has already added. With no pump
    /// paired there is none: anything saved is left from a pump whose forget couldn't delete it.
    func loadSavedEvents() async {
        guard let historySink else { return }
        guard record.pairing != nil else {
            await historySink.clearEvents()
            return
        }
        addEvents(await historySink.loadEvents(limit: Self.logbookLimit))
    }

    struct SavedHistory: Sendable {
        /// `nil`: nothing of the pump's log as it is now.
        let last: UInt32?
    }

    /// A launch that couldn't open its store synced all the same, as a bolus's outcome may be waiting for that, and noted
    /// records as held that were never saved. Finds how far the store really goes; `giveUpUnsavedHistory` then has the
    /// rest read again. A few records that mean nothing to the store may be read again too.
    func lookForUnsavedHistory() async {
        guard let historySink, let pump = record.pairing?.trustedSerial else { return }
        let newest: UInt32?
        do { newest = try await historySink.newestSequence(of: pump) } catch { return }
        guard record.pairing?.trustedSerial == pump, let top = record.coverage.ranges.last?.upperBound else { return }
        if let newest, newest > top {
            // At most one page is saved without being noted as held. More than that is from before the log started over.
            guard UInt64(newest - top) > pageCount(config.historySyncBatch) else { return }
            savedHistory = SavedHistory(last: nil)
        } else if newest != top {
            savedHistory = SavedHistory(last: newest)
        }
    }

    /// Only once the pump's log has shown that it didn't start over, which is told by the newest record held: an unknown
    /// bolus from before that must stay unknown.
    private func giveUpUnsavedHistory() {
        guard let saved = savedHistory else { return }
        savedHistory = nil
        record.coverage = record.coverage.through(saved.last)
        saveRecord()
    }

    // MARK: - The whole log, for the copy of it

    /// Has every record of the pump's log read for its copy, held or not, newest first, in turns after each sync. They go
    /// to the copy alone, as the pump sent them: the history has its own, dated when they came, and a clock set since then
    /// would date them wrong.
    public func readWholeLogAgain() {
        olderReadGeneration[.copy, default: 0] += 1
        record.wholeLog = WholeLogRead()
        record.wholeLogLacksRecords = false
        saveRecord()
        due[.history] = uptime()
    }

    public func stopReadingWholeLogAgain() {
        olderReadGeneration[.copy, default: 0] += 1
        guard record.wholeLog != nil || record.wholeLogLacksRecords else { return }
        record.wholeLog = nil
        record.wholeLogLacksRecords = false
        saveRecord()
    }

    public var isReadingWholeLogAgain: Bool { record.wholeLog != nil }
    /// The pump's battery is low, so that waits.
    public var wholeLogWaitsForBattery: Bool { record.wholeLog != nil && batteryHolds(.copy) == true }
    public var wholeLogLacksRecords: Bool { record.wholeLogLacksRecords }

    // MARK: - The log back to a date, for whoever asked for it

    /// Has the pump's log read from its newest record back to `date`, held or not, in the same turns as the whole log and
    /// before it. The records go to `PumpHistorySink.keepReadBack` alone. Another such read is given up for this one.
    public func readBack(to date: Date) {
        olderReadGeneration[.back, default: 0] += 1
        record.readBack = LogReadBack(to: date)
        saveRecord()
        due[.history] = uptime()
    }

    public func stopReadingBack() {
        olderReadGeneration[.back, default: 0] += 1
        guard record.readBack != nil else { return }
        record.readBack = nil
        saveRecord()
    }

    /// `nil` when nothing was asked for, or it was lost: another pump was paired, or the pump's log started over.
    public var readBackStatus: LogReadBackStatus? {
        guard let read = record.readBack, let pump = record.pairing?.trustedSerial else { return nil }
        if let done = read.done { return .done(pump: pump, clock: done.clock, hasNewest: done.hasNewest) }
        return .reading(reached: read.reached, waitsForBattery: batteryHolds(.back) == true)
    }

    // MARK: - Reading on in older records

    /// What the pump's older records are read again for.
    enum OlderRead: Hashable { case copy, back }

    private func older(_ what: OlderRead) -> WholeLogRead? {
        switch what {
        case .copy: record.wholeLog
        case .back: record.readBack.flatMap { $0.isReading ? $0.log : nil }
        }
    }

    private func setOlder(_ what: OlderRead, _ read: WholeLogRead) {
        switch what {
        case .copy: record.wholeLog = read
        case .back: record.readBack?.log = read
        }
        saveRecord()
    }

    /// Such a read keeps the radio busy for long, so a low battery stops it with the app in front too, and across
    /// launches. `nil` with no reading to go by.
    private func batteryHolds(_ what: OlderRead) -> Bool? {
        guard let percent = state.batteryIfFresh(thresholds: freshness, now: clock())?.percent else { return nil }
        let held = older(what)?.waitsForBattery == true
        let holds = percent <= config.lowBatteryPauseAt || (held && percent <= config.lowBatteryResumeAbove)
        if var read = older(what), holds != held {
            read.waitsForBattery = holds
            setOlder(what, read)
        }
        return holds
    }

    /// Nothing else wants the pump: no bolus is under way or being prepared, no other history job waits, and the next sync
    /// isn't due.
    private func mayReadOn(_ what: OlderRead, _ generation: Int) -> Bool {
        generation == olderReadGeneration[what, default: 0] && older(what) != nil && state.link.isConnected
            && identityTrusted && (due[.history].map { $0 > uptime() } ?? true) && historyWaiters.isEmpty
            && !historyPagesHeld && !bolusUnderway && preparingDose == 0 && batteryHolds(what) == false
            // How far back a record is depends on the pump's clock.
            && (what == .copy || (anchor != nil && !pumpClockUnsure))
    }

    /// Reads on in the older records. The sync before it has ended and given up the stream, so new records, the logbook, an
    /// upload and whoever asked for that sync never wait for this. What stops it leaves the rest for the turn after the
    /// next sync.
    func readOnInWholeLog() async {
        guard !readingWholeLog else { return }
        readingWholeLog = true
        defer { readingWholeLog = false }
        await acquireHistory(sync: true)
        defer { releaseHistory() }
        // As the newest sync read them: another may have gone first.
        guard let status = wholeLogTurn, status.numEntries > 0, status.lastSequenceNum >= status.firstSequenceNum
        else { return }
        wholeLogTurn = nil
        await readOn(.back, status)
        await readOn(.copy, status)
    }

    private func readOn(_ what: OlderRead, _ status: HistoryLogStatusResponse) async {
        guard older(what) != nil else { return }
        let generation = olderReadGeneration[what, default: 0]
        var last = status.lastSequenceNum
        // The clock read once every record up to `last` was in.
        var placedBy: PumpClockAnchor?
        func next() -> ClosedRange<UInt32>? {
            let floor = what == .back ? record.readBack?.floor ?? 0 : 0
            return older(what)?.next(first: max(status.firstSequenceNum, floor), last: last)
        }
        // A pump that isn't sending costs a turn a few quiet waits, not one for each page of its log.
        var unanswered = 0
        while unanswered < Self.wholeLogUnansweredPages, mayReadOn(what, generation) {
            guard let window = next() else {
                guard what == .back, older(what)?.skipped.ranges.isEmpty == true else { break }
                // The clock its records are placed by is read last. A record the pump added since may be of its clock
                // being set, so it is read too.
                guard let now = await newestAfterReadingClock(), now.sequence >= last, mayReadOn(what, generation)
                else {
                    return
                }
                guard now.sequence > last else {
                    placedBy = now.clock
                    break
                }
                last = now.sequence
                continue
            }
            let top = window.upperBound
            let count = min(pageCount(config.historySyncBatch), UInt64(top - window.lowerBound) + 1)
            let page = (top - UInt32(count - 1))...top
            guard let answered = await readPage(page, what, generation) else { return }
            guard let rest = missing(in: page, what).last else { continue }
            // What didn't come is asked for once more, unless the pump refused the page or never answered.
            if answered {
                guard mayReadOn(what, generation), await readPage(rest, what, generation) != nil else { return }
            }
            let still = missing(in: page, what)
            if still == [page] { unanswered += 1 }
            if !still.isEmpty, var read = older(what) {
                read.skipped = still.reduce(read.skipped) { $0.inserting($1) }
                setOlder(what, read)
            }
        }
        guard mayReadOn(what, generation), var read = older(what), next() == nil else { return }
        let lacks = !read.skipped.ranges.isEmpty
        if lacks, read.passes < Self.wholeLogPasses - 1 {
            // What is missing is asked for again after the next sync.
            read.passes += 1
            read.skipped = HistoryCoverage()
            return setOlder(what, read)
        }
        switch what {
        case .copy:
            record.wholeLog = nil
            record.wholeLogLacksRecords = lacks
        case .back:
            if placedBy == nil {
                // Not read above, where the pump holds records back.
                guard let now = await newestAfterReadingClock(), now.sequence == last, mayReadOn(what, generation)
                else {
                    return
                }
                placedBy = now.clock
            }
            record.readBack?.done = placedBy.map { .init(clock: $0, hasNewest: read.received.contains(last)) }
        }
        saveRecord()
    }

    /// Reads the pump's clock, then the number of its newest record. `nil` when either didn't come.
    private func newestAfterReadingClock() async -> (clock: PumpClockAnchor, sequence: UInt32)? {
        guard
            case .reply = await exchange(
                TimeSinceResetRequest(), priority: .history, deadline: config.backgroundReadDeadline),
            let anchor,
            case .reply(let reply) = await exchange(
                HistoryLogStatusRequest(), priority: .history, deadline: config.backgroundReadDeadline)
        else { return nil }
        return (reply.message as? HistoryLogStatusResponse).map { (anchor, $0.lastSequenceNum) }
    }

    /// The silent pages one turn puts up with, and how often what is missing is asked for in all.
    private static let wholeLogUnansweredPages = 3, wholeLogPasses = 5

    private func missing(in page: ClosedRange<UInt32>, _ what: OlderRead) -> [ClosedRange<UInt32>] {
        older(what)?.received.missing(first: page.lowerBound, last: page.upperBound) ?? []
    }

    /// Reads one page, keeps it and notes the records that came. False when the pump refused it or didn't answer, and
    /// `nil` when the read can't go on now.
    private func readPage(_ page: ClosedRange<UInt32>, _ what: OlderRead, _ generation: Int) async -> Bool? {
        guard let historySink, let pump = record.pairing?.trustedSerial else { return nil }
        // As a sync's page, which steps aside once a bolus is followed (`withdrawHeldSyncPage`).
        let records = await fetchPage(
            top: page.upperBound, count: page.count, priority: .history, deadline: config.backgroundReadDeadline)
        guard generation == olderReadGeneration[what, default: 0] else { return nil }
        guard let records else { return pageWithdrawn || pageLostToADrop || !state.link.isConnected ? nil : false }
        guard !records.isEmpty else { return true }
        do {
            switch what {
            case .copy:
                var batch = PumpHistoryBatch()
                batch.pump = pump
                batch.log = records
                try await historySink.record(batch)
            case .back: try await historySink.keepReadBack(records, pump: pump)
            }
        } catch { return nil }
        // Stopped while the page was being kept, it may have been kept after the rest was deleted. Another read can't have
        // begun: this one still has the stream.
        if what == .back, record.readBack == nil { await historySink.dropReadBack() }
        // Stopped or started over meanwhile, what was kept may be another's by now.
        guard generation == olderReadGeneration[what, default: 0], var read = older(what) else { return nil }
        let events = HistoryProjection.events(records)
        if what == .back, let anchor { record.readBack?.passed(events, in: page, anchor: anchor) }
        read.received = runs(of: Set(events.map(\.sequenceNum)), in: page).reduce(read.received) { $0.inserting($1) }
        setOlder(what, read)
        return true
    }

    // MARK: - Emptying the logbook

    /// Empties the logbook, in memory and saved, as when the user erases the phone's history. A new
    /// pairing does this too: its history is fetched again from the start, and another pump's events
    /// would otherwise stay in its logbook and hide its own records that share their sequence numbers.
    public func clearLogbook() async {
        await acquireHistory()
        await dropLogbook()
        releaseHistory()
    }

    /// The caller holds the history lock, so a page being saved now can't add its events afterwards.
    func dropLogbook() async {
        historyEvents = []
        await historySink?.clearEvents()
    }

    func addEvents(_ events: [HistoryEvent]) {
        guard !events.isEmpty else { return }
        let held = Set(historyEvents.map(\.id))
        historyEvents = (historyEvents + events.filter { !held.contains($0.id) }).sorted(by: HistoryEvent.newestFirst)
        if historyEvents.count > Self.logbookLimit {
            historyEvents.removeLast(historyEvents.count - Self.logbookLimit)
        }
    }

    // MARK: - Settling unknown outcomes

    /// Settles each unknown outcome the paired pump's history can speak for: delivered with the amount
    /// history records, or failed when history shows the bolus never started. The completed boluses the
    /// phone already holds (`PumpHistorySink.completedBoluses`) are looked at first, which costs the pump
    /// nothing. Then the pump's log is searched, a few times a connection and at most
    /// `reconcileSearchesPerEntry` times for one bolus across launches: an outcome confirmed on the pump no
    /// longer blocks, and searching for it after every connection would only drain the pump's battery.
    /// Anything still unknown after that waits for a sync page that holds its record, or for the user.
    ///
    /// The tick sets `reconciling` before any suspension, and leaves a try asked for meanwhile in place, so
    /// it runs once this ends.
    func reconcileUnknownOutcomes() async {
        defer { reconciling = false }
        guard state.link.isConnected, identityTrusted, let pumpKey = record.pairing?.pumpKey else { return }
        let unknown = await ledger.ledger.unknownOutcomes
        // A bolus no longer unknown needs no mark, and no count.
        let keys = Set(unknown.map(\.key))
        let marked = record.beforeHistoryRestart.intersection(keys)
        let searches = record.historySearches.filter { keys.contains($0.key) }
        if marked != record.beforeHistoryRestart || searches != record.historySearches {
            record.beforeHistoryRestart = marked
            record.historySearches = searches
            saveRecord()
        }
        guard !unknown.isEmpty else { return }
        if let held = await historySink?.completedBoluses(), !held.isEmpty {
            await settleUnknownOutcomes(from: held)
        }
        var stillDelivering = false
        // A pump with no screen: its status records first. A bolus they show running isn't searched for in
        // history meanwhile (that would use up its searches while it runs) and is looked at again at its pace.
        var running = PumpRecordsLook()
        if connectionCapabilities?.unknownOutcome == .pumpRecordsThenClearInApp {
            running = await settleFromPumpRecords(pumpKey: pumpKey)
        }
        for entry in await searchable(pumpKey: pumpKey) where !running.keys.contains(entry.key) {
            guard let bolusId = entry.bolusId else { continue }
            let result = await searchHistory(
                for: bolusId, acceptedAt: entry.pumpClockAtAcceptance, notBefore: earliestRecordTime(for: entry))
            // A search counts once it ran on a link that held to its end, and the bolus wasn't still going.
            if result != .delivering, state.link.isConnected {
                record.historySearches[entry.key, default: 0] += 1
                saveRecord()
            }
            switch result {
            case .completed(let found):
                guard names(found, entry) else { continue }
                await settle(entry.key, .deliveredFromHistory(found.deliveredUnits, pumpKey: pumpKey))
            case .absent:
                // The pump's log restarted after this bolus: the new log can't show it never started.
                guard !record.beforeHistoryRestart.contains(entry.key) else { break }
                await settle(entry.key, .absentFromHistory(pumpKey: pumpKey))
            case .delivering:
                stillDelivering = true
            case .present, .inconclusive:
                break
            }
        }
        if let again = running.lookAgainIn {
            let delay = stillDelivering ? min(again, config.reconcileWhileDelivering) : again
            scheduleReconcile(at: uptime().addingTimeInterval(delay))
            return
        }
        guard await !searchable(pumpKey: pumpKey).isEmpty else { return }
        // A bolus the pump is still delivering is looked at again soon, and doesn't use up a try.
        if stillDelivering {
            scheduleReconcile(at: uptime().addingTimeInterval(config.reconcileWhileDelivering))
            return
        }
        reconcileAttempts += 1
        if reconcileAttempts < config.reconcileAttemptsPerConnection {
            scheduleReconcile(at: uptime().addingTimeInterval(config.reconcileInterval))
        }
    }

    /// The unknown boluses a pump with no screen is running, and how soon to look at them again.
    struct PumpRecordsLook {
        var keys: Set<RemoteBolusLedger.Key> = []
        var lookAgainIn: TimeInterval?

        mutating func add(_ key: RemoteBolusLedger.Key, in delay: TimeInterval) {
            keys.insert(key)
            lookAgainIn = min(lookAgainIn ?? delay, delay)
        }
    }

    /// What a pump's status records say of one unknown bolus.
    enum PumpRecordsVerdict: Equatable {
        /// The last-bolus record names it, finished, with this much delivered.
        case delivered(Double)
        /// None is running, and the last bolus comes before it on the bolus-id counter: it never started.
        case neverStarted
        /// The pump is running it now.
        case running
        /// The records don't say.
        case undecided
    }

    /// A pump with no screen: each unknown outcome is settled from the pump's own status records, at once and
    /// on every connection, as a third-party Mobi driver settles an unanswered bolus. The bolus running is
    /// left to finish; LastBolusStatus C naming it, finished, settles how much went in; with none running and
    /// that record's bolus before it on the pump's 16-bit bolus-id counter, it never started (a bolus
    /// cancelled while the pump still answers `requesting` leaves no record, on record for a Mobi). An
    /// extended bolus whose later part ExtendedBolusStatus still names is running too. Whatever they leave
    /// goes on to history and then to the user. Returns the ones running, to look at again at their pace.
    func settleFromPumpRecords(pumpKey: String) async -> PumpRecordsLook {
        var look = PumpRecordsLook()
        let entries = await ledger.ledger.unknownOutcomes.filter {
            $0.bolusId != nil && RemoteBolusLedger.comparePumpKey($0.pumpKey, to: pumpKey) == .matches
        }
        guard !entries.isEmpty, state.link.isConnected, connectionCapabilities?.lastBolusForm == .c else {
            return look
        }
        // The extended boluses of this pump whose later part ran: a bolus all now may have run alongside them.
        let laterPartBolusIds = Set(
            await ledger.ledger.allEntries.filter {
                $0.laterPartSince != nil && RemoteBolusLedger.comparePumpKey($0.pumpKey, to: pumpKey) == .matches
            }
            .compactMap(\.bolusId))
        // The bolus in progress first: a bolus that ends between the two reads is then in the record, never
        // missing from both.
        guard case .reply(let first) = await exchange(CurrentBolusStatusRequest(), priority: .reconcile),
            let current = first.message as? CurrentBolusStatusResponse,
            current.cargo.count >= CurrentBolusStatusResponse.props.size
        else { return look }
        // An extended bolus's later part, read before the record for the same reason.
        var extendedStatus: ExtendedBolusStatusResponse?
        if entries.contains(where: { if case .extended = $0.request.shape { true } else { false } }),
            case .reply(let reply) = await exchange(ExtendedBolusStatusRequest(), priority: .reconcile)
        {
            extendedStatus = reply.message as? ExtendedBolusStatusResponse
        }
        let read = LastBolusStatusV3Request()
        guard case .reply(let second) = await exchange(read, priority: isSuspected(read) ? .probe : .reconcile),
            let last = second.message as? LastBolusStatusV3Response,
            last.cargo.count >= LastBolusStatusV3Response.props.size
        else { return look }
        for entry in entries {
            if case .extended = entry.request.shape, let id = entry.bolusId {
                // Without the later part's status nothing is settled, nor searched for this round: it may still run.
                guard let status = extendedStatus else {
                    look.keys.insert(entry.key)
                    continue
                }
                // Running, as the pump says, while its own times allow; past them, "running" isn't believed,
                // and the record or the user settles it.
                if Self.extendedRunning(status, bolusId: id), extendedMayStillRun(entry) {
                    look.add(entry.key, in: config.extendedPollInterval)
                    continue
                }
            }
            switch Self.pumpRecordsVerdict(
                for: entry, current: current, last: last, notBefore: earliestRecordTime(for: entry),
                acceptedAt: entry.pumpClockAtAcceptance, logRestarted: record.beforeHistoryRestart.contains(entry.key),
                laterPartBolusIds: laterPartBolusIds)
            {
            case .delivered(let units): await settle(entry.key, .deliveredFromHistory(units, pumpKey: pumpKey))
            case .neverStarted: await settle(entry.key, .neverStarted(pumpKey: pumpKey))
            case .running: look.add(entry.key, in: config.reconcileWhileDelivering)
            case .undecided: break
            }
        }
        return look
    }

    /// What `current` (CurrentBolusStatus) and `last` (LastBolusStatus C), read in that order, say of `entry`.
    /// Pure, so each rule is tested alone.
    ///
    /// - Parameter notBefore: the earliest pump time `entry`'s record can carry (`earliestRecordTime`); a
    ///   record older than it with the same ID is another bolus. Without it, no record settles `entry`.
    /// - Parameter acceptedAt: the pump's clock when it granted `entry`'s permission. "Never started" needs the
    ///   last record's bolus to be from before then: a later bolus's record, whatever its ID (one from another
    ///   counter, say), says nothing about this one.
    /// - Parameter logRestarted: the pump's log restarted after `entry`, which may mean the pump reset, and
    ///   then neither its counter nor an old record with the same ID says anything about this bolus.
    /// - Parameter laterPartBolusIds: the ledger's extended boluses on this pump whose later part ran. A standard
    ///   half naming one is that bolus's now part, which a bolus all now during its later part may not have
    ///   replaced on a Mobi (guess #66): it never says this bolus never started.
    static func pumpRecordsVerdict(
        for entry: RemoteBolusLedger.Entry, current: CurrentBolusStatusResponse, last: LastBolusStatusV3Response,
        notBefore: UInt32?, acceptedAt: UInt32?, logRestarted: Bool, laterPartBolusIds: Set<Int> = []
    ) -> PumpRecordsVerdict {
        guard let id = entry.bolusId else { return .undecided }
        // Any status but "none" naming it may be it running, a status not on record (a pause) included.
        if current.statusId != 0, current.bolusId == id { return .running }
        guard !logRestarted, let notBefore else { return .undecided }
        let recent = { (stamp: Int) in UInt32(truncatingIfNeeded: stamp) >= notBefore }
        switch entry.request.shape {
        case .now(let units):
            if last.standardBolusStatus == .finished, last.standardBolusId == id, recent(last.standardBolusTimestamp),
                abs(Double(last.standardBolusRequestedVolume) / 1000 - units) <= 0.01
            {
                return .delivered(Double(last.standardBolusDeliveredVolume) / 1000)
            }
            // Nothing running: status 0 exactly. Any other, on record or not, may be a bolus going on.
            guard current.statusId == 0, last.standardBolusStatus == .finished, last.standardBolusId > 0,
                !laterPartBolusIds.contains(last.standardBolusId), precedes(last.standardBolusId, id), let acceptedAt,
                UInt32(truncatingIfNeeded: last.standardBolusTimestamp) <= acceptedAt
            else { return .undecided }
            return .neverStarted
        case .extended(let nowUnits, let laterUnits, _):
            // Settled only once both parts are known finished: a later part still running, or a record of
            // half of it, is no outcome. The now part is the standard half naming it, or, once a bolus all now
            // during the later part has taken that half's place, the amount recorded when the now part ended.
            guard LastBolusStatusV3Response.BolusStatus(rawValue: last.extendedBolusStatusId) == .finished,
                last.extendedBolusId == id, recent(last.extendedBolusTimestamp),
                abs(Double(last.extendedBolusRequestedVolume) / 1000 - laterUnits) <= 0.01
            else { return .undecided }
            let later = Double(last.extendedBolusDeliveredVolume) / 1000
            guard nowUnits > 0 else { return .delivered(later) }
            if last.standardBolusStatus == .finished, last.standardBolusId == id {
                return .delivered(later + Double(last.standardBolusDeliveredVolume) / 1000)
            }
            return entry.nowPartDeliveredUnits.map { .delivered(later + $0) } ?? .undecided
        }
    }

    /// Whether an extended bolus could still be running by its own times: no later than its acceptance on the
    /// pump's clock, its duration and the longest a bolus is followed. With either clock unknown, it may.
    func extendedMayStillRun(_ entry: RemoteBolusLedger.Entry) -> Bool {
        guard case .extended(_, _, let duration) = entry.request.shape else { return false }
        guard let accepted = entry.pumpClockAtAcceptance, let now = anchor?.pumpTime(at: clock()) else { return true }
        return Double(now) <= Double(accepted) + duration + config.deliveryTrackingLimit
    }

    /// Whether bolus ID `earlier` comes before `later` on the pump's 16-bit counter, wrapping: by less than
    /// half the counter.
    static func precedes(_ earlier: Int, _ later: Int) -> Bool {
        let distance = (later - earlier) & 0xFFFF
        return distance != 0 && distance < 0x8000
    }

    /// The unknown outcomes the pump's log may still be searched for: with a bolus ID from this pump, a
    /// time its record can't be older than (without one no record settles it, so a search would only cost
    /// the pump), and searched fewer than `reconcileSearchesPerEntry` times.
    private func searchable(pumpKey: String) async -> [RemoteBolusLedger.Entry] {
        await ledger.ledger.unknownOutcomes.filter {
            $0.bolusId != nil && RemoteBolusLedger.comparePumpKey($0.pumpKey, to: pumpKey) != .mismatch
                && earliestRecordTime(for: $0) != nil
                && record.historySearches[$0.key, default: 0] < config.reconcileSearchesPerEntry
        }
    }

    /// Asks for a try at `time`, unless one is already asked for sooner.
    func scheduleReconcile(at time: Uptime) {
        nextReconcileAt = nextReconcileAt.map { min($0, time) } ?? time
    }

    /// Settles, as delivered, each unknown outcome a completed bolus in `completed` names, with a search's
    /// checks (`names`), confirmed on the pump or not: records the phone reads or holds anyway cost the pump
    /// nothing more.
    func settleUnknownOutcomes(from completed: [HistoryBolus]) async {
        guard !completed.isEmpty, let pumpKey = record.pairing?.pumpKey else { return }
        for entry in await ledger.ledger.unknownOutcomes {
            guard let bolusId = entry.bolusId,
                RemoteBolusLedger.comparePumpKey(entry.pumpKey, to: pumpKey) != .mismatch,
                let found = completed.filter({ $0.bolusId == bolusId && names($0, entry) }).max(by: {
                    $0.pumpTime < $1.pumpTime
                })
            else { continue }
            await settle(entry.key, .deliveredFromHistory(found.deliveredUnits, pumpKey: pumpKey))
        }
    }

    /// Whether `found` is `entry`'s bolus: written after the bolus could have been accepted
    /// (`earliestRecordTime`), in the log the bolus was recorded in (not one restarted since), and with the
    /// request's amount when the record states one. A bolus ID and amount alone may be an older bolus's.
    func names(_ found: HistoryBolus, _ entry: RemoteBolusLedger.Entry) -> Bool {
        // An extended bolus is two records in history, one per part, and neither is the bolus: it settles only
        // from the pump's last-bolus record with both halves finished.
        if case .extended = entry.request.shape { return false }
        guard !record.beforeHistoryRestart.contains(entry.key), let earliest = earliestRecordTime(for: entry),
            found.pumpTime >= earliest
        else { return false }
        return !(found.requestedUnits > 0 && abs(found.requestedUnits - entry.request.totalUnits) > 0.01)
    }

    /// The earliest pump time a record of `entry`'s bolus can carry: its acceptance on the pump's clock, less
    /// `reconcileMargin`. With no pump clock at acceptance, by the clock anchor: from when its outcome became
    /// unknown less the longest a bolus is followed, or from its last move, each less the margin. `nil` when
    /// neither can be worked out: then no record settles it, and only the user can (ASSUMPTIONS #42).
    func earliestRecordTime(for entry: RemoteBolusLedger.Entry) -> UInt32? {
        if let accepted = entry.pumpClockAtAcceptance {
            return accepted > config.reconcileMargin ? accepted - config.reconcileMargin : 0
        }
        guard let anchor else { return nil }
        let margin = TimeInterval(config.reconcileMargin)
        let from: Date =
            if case .unknown(let since) = entry.outcome {
                since.addingTimeInterval(-(config.deliveryTrackingLimit + margin))
            } else {
                entry.updatedAt.addingTimeInterval(-margin)
            }
        return anchor.pumpTime(at: from)
    }

    /// Looks for `bolusId` in history, newest first, at most `reconcileMaxPages` pages back.
    ///
    /// - Parameter acceptedAt: the pump's clock when it granted the bolus's permission. Only with it can
    ///   the search show the bolus absent: by reaching records older than it (less a margin) with no record
    ///   naming the bolus.
    /// - Parameter notBefore: the earliest pump time a record of this bolus can carry. A completed record
    ///   older than it is another bolus that had the same ID, and isn't taken for this one.
    func searchHistory(for bolusId: Int, acceptedAt: UInt32?, notBefore: UInt32? = nil) async -> HistorySearchResult {
        await acquireHistory()
        let result = await runSearch(for: bolusId, acceptedAt: acceptedAt, notBefore: notBefore)
        releaseHistory()
        return result
    }

    private func runSearch(for bolusId: Int, acceptedAt: UInt32?, notBefore: UInt32?) async -> HistorySearchResult {
        guard state.link.isConnected else { return .inconclusive }
        if case .reply(let reply) = await exchange(CurrentBolusStatusRequest(), priority: .reconcile),
            let status = reply.message as? CurrentBolusStatusResponse, status.isActive, status.bolusId == bolusId
        {
            return .delivering
        }
        guard case .reply(let reply) = await exchange(HistoryLogStatusRequest(), priority: .reconcile),
            let status = reply.message as? HistoryLogStatusResponse, status.numEntries > 0,
            status.lastSequenceNum >= status.firstSequenceNum
        else { return .inconclusive }
        // A restart found here, before a sync sees it, still marks the boluses from before it.
        _ = await historyRestarted(status)
        var mentioned = false
        var clockChanged = false
        // Records the search went past without receiving: with any, it can never show the bolus absent.
        var gap = false
        var top = status.lastSequenceNum
        for _ in 0..<config.reconcileMaxPages {
            let count = Int(min(pageCount(config.historyPageSize), UInt64(top - status.firstSequenceNum) + 1))
            let start = top - UInt32(count - 1)
            // A page this pump's class is suspected of rejecting is a probe, as every such read is, and stays held
            // while a bolus is followed; an untested one that goes then (`isSettlingSearchPage`) has a short
            // deadline, so a pump silent on it doesn't hold a cancel behind it for long.
            let request = HistoryLogRequest(startLog: top, numberOfLogs: count)
            let records = await fetchPage(
                top: top, count: count, priority: isSuspected(request) ? .probe : .reconcile,
                deadline: followingBolus && isUntested(request) ? config.searchPageDeadlineWhileFollowing : nil)
            guard let records else { return mentioned ? .present : .inconclusive }
            if let completed = HistoryProjection.completedBoluses(records).last(where: {
                $0.bolusId == bolusId && $0.pumpTime >= (notBefore ?? 0)
            }) {
                return .completed(completed)
            }
            let events = HistoryProjection.events(records)
            if events.contains(where: { HistoryProjection.bolusId(of: $0) == bolusId }) { mentioned = true }
            if events.contains(where: HistoryProjection.isClockChange) { clockChanged = true }
            // A page answered with nothing: the pump isn't sending this part of its log now.
            if records.isEmpty { return mentioned ? .present : .inconclusive }
            if records.count < count {
                // A page cut short: the next one asks from the newest record that didn't arrive, so nothing the
                // search goes past is missing. When even the page's top didn't arrive, only that record is gone
                // past, and the search can no longer show the bolus absent.
                let held = Set(events.map(\.sequenceNum))
                guard let missing = stride(from: top, through: start, by: -1).first(where: { !held.contains($0) })
                else { break }
                if missing == top {
                    gap = true
                    guard top > status.firstSequenceNum else { break }
                    top -= 1
                } else {
                    top = missing
                }
                continue
            }
            if let oldest = events.map(\.pumpTimeSec).min() {
                if let acceptedAt, UInt64(oldest) + UInt64(config.reconcileMargin) < UInt64(acceptedAt) {
                    if mentioned { return .present }
                    return clockChanged || gap ? .inconclusive : .absent
                }
                // Past the oldest time a record of this bolus can carry: nothing further back is its record.
                if let notBefore, oldest < notBefore { return mentioned ? .present : .inconclusive }
            }
            guard start > status.firstSequenceNum else { break }
            top = start - 1
        }
        return mentioned ? .present : .inconclusive
    }
}

extension RequestResult {
    /// The link dropped before the pump answered: queued and never sent, or sent and never answered.
    var lostToADrop: Bool { self == .notSent(.connectionLost) || self == .unknown(.connectionLost) }
}
