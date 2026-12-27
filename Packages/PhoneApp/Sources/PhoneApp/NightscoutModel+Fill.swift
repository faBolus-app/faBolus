import Foundation
import HistoryStore
import NightscoutUpload
import PumpSession
import faBolusCore

/// Sending the site past days it lacks, read back from the pump's own log. The user starts it, sees what would go, and
/// says yes. It follows the uploads in their one task, so nothing else is sent between its look at the site and its last
/// record.
extension NightscoutModel {
    public enum Fill: Sendable, Equatable {
        /// `reached`: how far back the pump's log was read, about.
        case reading(reached: Date?, waitsForBattery: Bool)
        /// Comparing with the site.
        case checking
        /// Waits for the user's yes.
        case ready(FillPlan)
        case sending(sent: Int, of: Int)
        case done(sent: Int)
        case failed(String)
    }

    /// The pump's log read back to a date, as the app has it done.
    struct PumpLogReader: Sendable {
        var start: @Sendable (_ to: Date) async -> Void
        var status: @Sendable () async -> LogReadBackStatus?
        /// Stops it, and deletes all that was kept for the fill.
        var stop: @Sendable () async -> Void
        /// `nil` when what was kept can't be read.
        var source: @Sendable (_ pump: UInt32, _ clock: PumpClockAnchor, _ hasNewest: Bool) async -> FillSource?
        /// The names of the records the user said yes to.
        var confirm: @Sendable (Set<String>) async throws -> Void
        var confirmed: @Sendable () async -> Set<String>?
    }

    public static let fillDays = [1, 7, 30]

    /// Something is on that the pump's log has records of.
    public var canFill: Bool {
        source?.pumpLog != nil && connection?.refused == false && choices.earliest != nil
    }

    /// One was started, and hasn't ended.
    public var isFilling: Bool { fillRequest != nil && fill != nil }

    /// Reads the pump's log back `days`, then compares it with the site. Nothing is sent before `confirmFill`.
    public func startFill(days: Int) async {
        guard canFill, let reader = source?.pumpLog else { return }
        await cancelFill()
        let from = clock().addingTimeInterval(-min(TimeInterval(days) * 86_400, FillPlan.longest))
        // First, or an upload that looks meanwhile would find no read and give the fill up.
        await reader.start(from.addingTimeInterval(-FillPlan.beforeReading))
        // Disconnected or turned off meanwhile.
        guard canFill else { return await reader.stop() }
        save(FillRequest(from: from))
        fill = .reading(reached: nil, waitsForBattery: false)
        log("fill of \(days) days started")
    }

    /// The user saw the plan and said yes: its records are sent, those that are still missing by then.
    public func confirmFill() async {
        guard case .ready(let plan) = fill, var request = fillRequest, !plan.items.isEmpty,
            fillChoices == choices, let reader = source?.pumpLog
        else { return }
        fill = .sending(sent: 0, of: plan.items.count)
        log("fill of \(plan.items.count) records confirmed")
        do { try await reader.confirm(Set(plan.items.map(\.name))) } catch {
            fill = .ready(plan)
            fillProblem = "This iPhone couldn’t note what to send. It may be short of space."
            return
        }
        // Cancelled meanwhile.
        guard fillRequest == request else { return }
        fillProblem = nil
        request.isConfirmed = true
        save(request)
        sync()
    }

    /// Gives it up, or forgets how it ended. What was sent stays on the site.
    public func cancelFill() async {
        guard fillRequest != nil || fill != nil else { return }
        if fillRequest != nil { log("fill given up") }
        await holding { forgetFill(nil) }
        await source?.pumpLog?.stop()
        sync()
    }

    /// What it waits for, in words for its page; `nil` when nothing is wrong. The regular upload goes first.
    public var fillTrouble: String? { isFilling ? fillProblem ?? problem : nil }

    /// Tries at once, without the wait after a failure.
    public func tryFillAgain() {
        fillProblem = nil
        tryAgain()
    }

    /// While its page is open: how far the pump's log was read.
    public func lookAtFill() async {
        guard let request = fillRequest, case .reading = fill, let reader = source?.pumpLog else { return }
        let status = await reader.status()
        guard fillRequest == request, case .reading = fill else { return }
        if case .reading(let reached, let waits) = status {
            fill = .reading(reached: reached, waitsForBattery: waits)
        } else {
            sync()
        }
    }

    private func save(_ request: FillRequest?) {
        fillRequest = request
        store.save(request)
    }

    private func forgetFill(_ end: Fill?) {
        save(nil)
        fill = end
        fillProblem = nil
        fillChoices = nil
        fillFailures = 0
        fillNotBefore = -.infinity
    }

    private func end(_ how: Fill) async {
        switch how {
        case .done(let sent): log("fill done: \(sent) records sent")
        case .failed: log("fill FAILED for good")
        default: break
        }
        forgetFill(how)
        await source?.pumpLog?.stop()
    }

    /// Goes on with it as far as it can now. In the uploads' task.
    func followFill() async {
        guard let request = fillRequest, let reader = source?.pumpLog, connection?.refused == false,
            uptime() >= fillNotBefore, choices.earliest != nil,
            // The site then has all that the regular upload has, so what the fill finds missing is.
            isUpToDate, let (uploader, builder) = currentUploader()
        else { return }
        let planned = choices
        if case .ready = fill, !request.isConfirmed, fillChoices == planned { return }
        let status = await reader.status()
        // Cancelled, or another began.
        guard fillRequest == request, !Task.isCancelled else { return }
        switch status {
        case nil:
            await end(.failed("Stopped: another pump was paired, or the pump’s log started over. Start again."))
        case .reading(let reached, let waits): fill = .reading(reached: reached, waitsForBattery: waits)
        case .done(let pump, let clock, let hasNewest):
            if !request.isConfirmed { fill = .checking }
            guard let log = await reader.source(pump, clock, hasNewest) else {
                return await end(.failed("What the pump sent couldn’t be read on this iPhone. Start again."))
            }
            do throws(NightscoutFailure) {
                let plan = try await uploader.planFill(
                    log, from: request.from, window: Self.window, builder: builder)
                guard fillRequest == request, !Task.isCancelled else { return }
                fillProblem = nil
                if request.isConfirmed, let wanted = await reader.confirmed() {
                    try await send(plan.items.filter { wanted.contains($0.name) }, uploader)
                } else {
                    // Shown again when what was said yes to is lost.
                    var request = request
                    request.isConfirmed = false
                    save(request)
                    fill = .ready(plan)
                    fillChoices = planned
                    self.log("fill ready: \(plan.items.count) records to send")
                }
            } catch { failed(error) }
        }
    }

    /// Only what was confirmed, and is still missing from the site as it is now.
    private func send(_ items: [UploadItem], _ uploader: NightscoutUploader) async throws(NightscoutFailure) {
        let before = fillRequest?.sent ?? 0, total = before + items.count
        fill = .sending(sent: before, of: total)
        try await uploader.sendFill(items) { [weak self] count in await self?.sent(count, of: total) }
        // The last answer may have come as it was cancelled.
        guard fillRequest != nil else { return }
        await end(.done(sent: total))
    }

    private func sent(_ count: Int, of total: Int) {
        guard var request = fillRequest else { return }
        request.sent += count
        save(request)
        fill = .sending(sent: request.sent, of: total)
        fillFailures = 0
    }

    private func failed(_ failure: NightscoutFailure) {
        guard fillRequest != nil else { return }
        switch failure {
        case .cancelled: return
        case .refused: noteRefusal()
        default: break
        }
        fillFailures += 1
        fillNotBefore = uptime() + Self.wait(afterFailures: fillFailures)
        fillProblem = failure.message
        log("fill FAILED: \(failure.code); next try in \(Int(Self.wait(afterFailures: fillFailures))) s")
    }
}

extension AppModel {
    static let fillFolderName = "nightscout-fill"
    private static let confirmedName = "confirmed.json"

    /// Stops reading the pump's log for a fill, and deletes what it sent.
    func deleteReadBack() async {
        await session.stopReadingBack()
        do { try await fillLog?.remove() } catch { AppErrors.note("fill records not deleted", error) }
    }

    func pumpLogReader() -> NightscoutModel.PumpLogReader? {
        guard let fillLog, let fillFolder, let store = historyStore else { return nil }
        let session = session, confirmed = fillFolder.appendingPathComponent(Self.confirmedName)
        return .init(
            start: { date in
                await session.stopReadingBack()
                try? await fillLog.remove()
                await session.readBack(to: date)
            }, status: { await session.readBackStatus },
            stop: { [weak self] in await self?.deleteReadBack() },
            source: { pump, clock, hasNewest in
                let kept: [BolusDetail]
                do { kept = try await store.bolusDetailsInBackground(sourceID: HistoryStoreSink.sourceID) } catch {
                    AppErrors.note("Nightscout: bolus details not read", error)
                    kept = []
                }
                let read = PumpReadBack(
                    await fillLog.records(of: pump), pump: pump, clock: clock, hasNewest: hasNewest, kept: kept)
                guard !read.all.isEmpty else { return nil }
                return FillSource(
                    pump: pump, records: read.records, all: read.all, begun: read.begun, ranges: read.ranges,
                    reaches: read.reaches, lostTrack: read.lostTrack, readAt: clock.phoneTime)
            },
            confirm: { names in
                try JSONEncoder().encode(names).write(
                    to: confirmed, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            },
            confirmed: {
                (try? Data(contentsOf: confirmed)).flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) }
            })
    }
}
