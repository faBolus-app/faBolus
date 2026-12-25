// Boluses while a watch holds the pump. This phone composes the dose and records that it asked; the watch checks, records
// and gives it, once, and its record says how it went. What this phone doesn't hear stays unknown and blocks, until the
// watch says, or the pump's own records do.

import CryptoKit
import Foundation
import TandemLink
import faBolusCore

/// What's known of the boluses that this phone asked the watch for.
struct WatchedDelivery {
    /// The request whose first word is waited for by `deliver`.
    var awaited: (name: String, continuation: CheckedContinuation<Void, Never>)?
    /// Those that the watch follows. As with one this phone follows, nothing the pump never answered goes meanwhile.
    var going: Set<RemoteBolusLedger.Key> = []
    /// The one that's being handed to the watch now. Asked about before that, the watch would rightly say it has none.
    var handing: RemoteBolusLedger.Key?
    /// Goes up with every word on one.
    var heard = 0
    /// Since when the watch hasn't been there, `nil` while it is.
    var goneSince: Uptime?
}

extension PumpSession {
    /// How the watch knows a request: who asked, and that one's ID. The watch keeps 64 characters.
    static func watchedName(_ key: RemoteBolusLedger.Key) -> String {
        let name = key.peerId + "/" + key.requestId
        guard name.utf8.count > 64 || name.utf8.contains(0) else { return name }
        return SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Asks the watch for `dose`, which the ledger has as requested, and waits until the bolus goes, has ended, or can't
    /// be told.
    func runDeliveryThroughWatch(
        _ dose: ComposedDose, key: RemoteBolusLedger.Key, startedAt: Uptime
    ) async -> BolusOutcome {
        guard let watchLink else { return await settle(key, .failed("The watch isn't connected. Nothing was sent.")) }
        if delivery?.cancelRequested == true { return await settle(key, .failed(Self.cancelledBeforeStartReason)) }
        let name = Self.watchedName(key)
        // From here a cancel is the watch's, which has it behind this.
        delivery?.initiateQueued = true
        watchedDelivery.handing = key
        let decision = await watchLink.give(
            dose, name: name, confirmedAgo: uptime().timeIntervalSince(startedAt),
            insulinReadAgo: dose.calculatorIOBReadAt.map { clock().timeIntervalSince($0) })
        watchedDelivery.handing = nil
        switch decision {
        case .taken: break
        case .notSent: return await settle(key, .failed("The bolus wasn't sent to the watch. Nothing was delivered."))
        case .refused(let why): return await settle(key, .failed(Self.watchRefused(why)))
        case .noAnswer:
            await watchLink.askAbout(name)
            return await watched(key, .init(outcome: .unknown(since: clock())))
        }
        while true {
            let heard = watchedDelivery.heard
            guard let outcome = await ledger.ledger.outcome(key) else { return .unknown(since: clock()) }
            guard outcome == .requested || outcome == .accepted else { return outcome }
            // The word may have come while the ledger was read.
            guard heard == watchedDelivery.heard else { continue }
            guard watchedDelivery.goneSince == nil else {
                return await watched(key, .init(outcome: .unknown(since: clock())))
            }
            await withCheckedContinuation { watchedDelivery.awaited = (name, $0) }
        }
    }

    public static func watchRefused(_ why: DeliveryRefusal) -> String {
        switch why {
        case .notConnected: return "The watch isn't connected to the pump. Nothing was delivered."
        case .blocked(.bolusInProgress): return "The watch is giving another bolus. Nothing was delivered."
        case .blocked(let block): return "Nothing was delivered. " + block.userMessage
        case .outdated: return "The watch gave a bolus meanwhile, so this one wasn't given. Review the dose again."
        case .notRecorded: return "The watch couldn't record the bolus, so it wasn't started."
        case .extendedNotOffered: return "This pump doesn't take an extended bolus."
        default: return "The watch couldn't take this bolus. Nothing was delivered."
        }
    }

    /// The watch's word on a bolus this phone asked for.
    func watchedBolus(_ name: String, _ said: WatchedBolus) async {
        guard
            let entry = await ledger.ledger.allEntries.last(where: {
                $0.givenByWatch == true && Self.watchedName($0.key) == name
            })
        else { return }
        await watched(entry.key, said)
        if let awaited = watchedDelivery.awaited, awaited.name == name { wakeWatchedDelivery() }
    }

    private func wakeWatchedDelivery() {
        watchedDelivery.heard += 1
        let awaited = watchedDelivery.awaited
        watchedDelivery.awaited = nil
        awaited?.continuation.resume()
    }

    @discardableResult
    private func watched(_ key: RemoteBolusLedger.Key, _ said: WatchedBolus) async -> BolusOutcome {
        let now = clock()
        let before = await ledger.ledger.entry(key)
        let outcome: BolusOutcome =
            switch said.outcome {
            // Whether that's so for certain is the ledger's to say.
            case nil: .unknown(since: now)
            case .stopped(let delivered, _):
                .stopped(delivered: delivered, requested: before?.request.totalUnits ?? delivered)
            case .unknown: .unknown(since: now)
            case let known?: known
            }
        let bolus = said.bolus.flatMap { bolus in
            record.pairing?.pumpKey.map { GivenBolus(pumpKey: $0, bolusId: bolus.id, pumpClock: bolus.pumpClock) }
        }
        do {
            if said.outcome == nil {
                try await ledger.markNotInWatch(
                    key, watchRecord: said.record,
                    reason: "The bolus never reached the watch, so nothing was delivered.", now: now)
            } else {
                try await ledger.follow(key, outcome, bolus: bolus, nowPartDelivered: said.nowPartDelivered, now: now)
            }
        } catch {
            sessionLog.error("bolus outcome not saved: \(String(describing: error), privacy: .public)")
        }
        guard let entry = await ledger.ledger.entry(key) else { return outcome }
        if entry.outcome == .delivering {
            watchedDelivery.going.insert(key)
        } else {
            watchedDelivery.going.remove(key)
        }
        if entry.outcome != before?.outcome {
            if entry.outcome == .delivering { lastDelivery = (uptime(), key.peerId) }
            emit(.bolusOutcome(key, entry.outcome))
        }
        if entry.laterPartSince != nil, before?.laterPartSince == nil { emit(.bolusLaterPart(key)) }
        return entry.outcome
    }

    /// The watch is there again, or gone. Back, it's asked how each bolus went that this phone doesn't know the end of.
    func watchIsThere(_ isThere: Bool) async {
        watchedDelivery.goneSince = isThere ? nil : watchedDelivery.goneSince ?? uptime()
        if !isThere { return wakeWatchedDelivery() }
        for entry in await ledger.ledger.allEntries where entry.givenByWatch == true && !entry.outcome.isFinal {
            // One that's recorded here and not handed over yet.
            let isNew = delivery?.key == entry.key && delivery?.initiateQueued == false
            guard !isNew, entry.key != watchedDelivery.handing else { continue }
            await watchLink?.askAbout(Self.watchedName(entry.key))
        }
    }

    /// A bolus goes on without its phone. With no word from the watch for as long as a followed bolus may be silent, it's
    /// unknown here.
    func watchedDeliveryTick(now: Uptime) {
        guard let gone = watchedDelivery.goneSince, now.timeIntervalSince(gone) > config.deliveryStatusSilence else {
            return
        }
        // Once.
        watchedDelivery.goneSince = .init(seconds: .greatestFiniteMagnitude)
        Task {
            for entry in await self.ledger.ledger.allEntries
            where entry.givenByWatch == true && entry.outcome.isInFlight {
                await self.watched(entry.key, .init(outcome: .unknown(since: self.clock())))
            }
        }
    }

    // MARK: Cancel

    func cancelThroughWatch(_ which: WatchedCancel) async -> (result: CancelResult, bolusId: Int?) {
        await watchLink?.cancel(which) ?? (.notConnected, nil)
    }
}
