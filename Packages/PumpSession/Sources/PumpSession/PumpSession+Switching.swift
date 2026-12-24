// Who holds the pump: this phone, or a watch that runs faBolus's firmware. A pump keeps one pairing, so whoever pairs
// ends the other's, and only the one that holds it may dose. It moves when the user asks, on either: the one that has it
// lets go first, and only then does the other pair. In between neither has it, and either can pair.

import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// Which device holds the pump's pairing.
public enum PumpHolder: Sendable, Equatable {
    /// This phone, or nobody that it knows of.
    case phone
    /// The watch, through which this phone reads the pump. nil when the watch has none: it was to pair and hasn't yet.
    case watch(WatchHolding?)
    /// The watch says it has the pump, and this phone has a pairing of its own that nothing has refused. This phone only
    /// reads until the user chooses.
    case both(WatchHolding)
}

extension PumpSession {
    public var holder: PumpHolder {
        if isWatchLed { return .watch(watchHolding) }
        guard let watchHolding, record.pairing != nil, watchHolding.link != .refused else { return .phone }
        return .both(watchHolding)
    }

    /// The watch said what it holds.
    func watchSays(_ holding: WatchHolding?) async {
        if !watchCanHoldPump {
            watchCanHoldPump = true
            emit(.pumpHolderChanged)
        }
        // Connected to the pump while this phone has a pairing of its own: the watch paired again since, by its user's
        // later choice. Asked to let go now, it would leave the pump with neither.
        if holding?.link == .ready, let scheme = record.pairing?.scheme, scheme != .watch { watchLetGo() }
        if record.watchIsToLetGo {
            guard holding != nil else { return watchLetGo() }
            // The user chose this phone while the watch was away. Until it says no, it's as good as done.
            guard !isAskingWatch else { return }
            isAskingWatch = true
            Task { await askWatchToLetGo(orElse: holding) }
            return
        }
        watchHolding = holding
        // Looked at again once that is over (`pairingGivenUp`).
        guard pendingPairing == nil else { return }
        if let holding {
            switch (holding.link, record.pairing) {
            case (.ready, nil):
                // This phone has none of its own: a new one, or one that lost it.
                await reachThroughWatch(model: holding.model, serial: holding.serial)
            case (.ready, let pairing?) where pairing.scheme == .watch:
                // The watch was paired with another pump since.
                if holding.serial != nil, pairing.trustedSerial != nil, pairing.trustedSerial != holding.serial {
                    await reachThroughWatch(model: holding.model, serial: holding.serial)
                }
            case (.ready, _?): await followWatchIfRefused()
            case (.refused, let pairing?) where pairing.scheme != .watch:
                // What the watch holds is of no more use, and it can't know why.
                if let watchLink { Task { _ = await watchLink.letGo() } }
            default: break
            }
        }
        if holder != toldHolder { holderChanged() }
    }

    /// The pump refused this phone's pairing, and the watch is connected to one: the watch has paired with it since.
    /// Returns whether this phone goes through the watch now.
    @discardableResult
    func followWatchIfRefused() async -> Bool {
        guard !isWatchLed, pendingPairing == nil, let watchHolding, watchHolding.link == .ready,
            case .failed(.authenticationRejected) = await connection.phase
        else { return false }
        await reachThroughWatch(model: watchHolding.model, serial: watchHolding.serial)
        return true
    }

    /// A pairing under way came to nothing. What the watch said meanwhile counts now.
    func pairingGivenUp() async {
        if let watchHolding { await watchSays(watchHolding) }
    }

    private func watchLetGo() {
        guard record.watchIsToLetGo else { return }
        record.watchIsToLetGo = false
        saveRecord()
    }

    private func askWatchToLetGo(orElse holding: WatchHolding?) async {
        let answer = await watchLink?.letGo() ?? .letGo
        isAskingWatch = false
        switch answer {
        case .letGo: watchLetGo()
        // Asked again when it's next heard of.
        case .noAnswer: break
        case .keptForBolus, .keptForUnknownBolus, .notDeleted:
            // It has more to it than this phone knew, so the user chooses again.
            watchLetGo()
            await watchSays(holding)
        }
    }

    func holderChanged() {
        toldHolder = holder
        state.support = currentSupport
        emit(.pumpHolderChanged)
    }

    /// Lets go of the pump, so that the watch can pair with it, and reads it through the watch from then on. Refused
    /// while a bolus goes or its outcome isn't known: whoever comes next couldn't settle it.
    public func giveToWatch() async -> LetGoAnswer {
        guard watchLink != nil else { return .noAnswer }
        if pendingPairing != nil { await endPairingScan() }
        guard !isWatchLed, let pairing = record.pairing else { return .letGo }
        guard writesUnderWay.isEmpty else { return .keptForBolus }
        writesUnderWay.insert(.unpair)
        // No bolus starts from here until the pump is let go of.
        bolusHolds += 1
        defer {
            bolusHolds -= 1
            writesUnderWay.remove(.unpair)
        }
        if let kept = await keepsPump() { return kept }
        // A Mobi is told, as when it's unpaired. It pairs again only on its pad, which the watch needs anyway.
        await tellPumpToUnpair()
        // One started on the pump, or by another app, meanwhile.
        if let kept = await keepsPump() { return kept }
        await reachThroughWatch(model: pairing.model, serial: pairing.trustedSerial)
        return .letGo
    }

    private func keepsPump() async -> LetGoAnswer? {
        if bolusUnderway || preparingDose > 0 { return .keptForBolus }
        switch await ledger.block {
        case .bolusInProgress: return .keptForBolus
        case .unknownOutcome: return .keptForUnknownBolus
        default: break
        }
        return await ledger.ledger.allEntries.contains(where: \.blocksNewBolus) ? .keptForUnknownBolus : nil
    }

    /// Asks the watch to let go of the pump. After that the user pairs with it here.
    /// - Parameter withoutAnswer: the user was told that the watch can't be asked, and goes on. If it comes back, its
    ///   pairing no longer works, or it says that it has one.
    public func takeFromWatch(withoutAnswer: Bool = false) async -> LetGoAnswer {
        guard let watchLink else { return .letGo }
        let answer = await watchLink.letGo()
        guard answer == .letGo || (answer == .noAnswer && withoutAnswer) else { return answer }
        watchHolding = nil
        if isWatchLed { await forgetPairing() } else { await tookPump() }
        record.watchIsToLetGo = answer == .noAnswer
        saveRecord()
        holderChanged()
        return .letGo
    }

    /// The watch's user wants the pump there.
    func watchWantsPump(_ id: UInt32) async {
        let answer = await giveToWatch()
        await watchLink?.answer(id, answer, lastBolus: ledger.ledger.ownLastGiven())
    }

    // MARK: What the watch gave

    /// The watch's last bolus, kept in case it's gone when its pump comes here.
    func watchGave(_ bolus: GivenBolus) async {
        // Whatever another remote composed before it was built on the state before that bolus.
        if isWatchLed, await ledger.ledger.lastGiven(pumpKey: bolus.pumpKey) != bolus {
            lastDelivery = (uptime(), StoredPairing.Scheme.watch.rawValue)
        }
        do { try await ledger.otherDeviceGave(bolus) } catch {
            sessionLog.error("the watch's last bolus not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// The pump was the watch's until now. Nothing boluses here before the pump's own records are read.
    func tookPump() async {
        do { try await ledger.tookPump() } catch {
            // It blocks all the same, until it's saved.
            sessionLog.error("taking the pump not saved: \(String(describing: error), privacy: .public)")
        }
        takeoverReads = 0
        nextTakeoverReadAt = uptime()
        emit(.bolusBlockChanged)
    }

    /// Reads the pump's records up to the last bolus that either device is known to have given, so that a bolus the
    /// watch gave counts here before the next one: none runs now, and the pump's last-bolus record or its history has
    /// got that far. The insulin on board of every dose is read from the pump each time, whoever bolused.
    func readRecordsOfTakenPump() async {
        defer { readingTakeover = false }
        guard await ledger.ledger.awaitsPumpRecords else { return }
        guard state.link.isConnected, identityTrusted, let pumpKey = record.pairing?.pumpKey else { return }
        guard case .reply(let reply) = await exchange(CurrentBolusStatusRequest(), priority: .reconcile),
            let status = reply.message as? CurrentBolusStatusResponse, status.statusId == 0
        else { return readTakeoverAgain(after: config.reconcileWhileDelivering) }
        if let mark = await ledger.ledger.lastGiven(pumpKey: pumpKey), await !recordsReach(mark) {
            guard state.link.isConnected else { return }
            takeoverReads += 1
            // How that bolus ended was known when the pump was let go of. A log that's read and says nothing of it (one
            // that restarted, or a clock that was set since) will say no more the next time.
            guard takeoverReads >= Self.takeoverReadsEnough else {
                return readTakeoverAgain(after: config.reconcileWhileDelivering)
            }
        }
        do { try await ledger.pumpRecordsRead() } catch {
            return readTakeoverAgain(after: config.reconcileInterval)
        }
        emit(.bolusBlockChanged)
    }

    static let takeoverReadsEnough = 3

    private func readTakeoverAgain(after delay: TimeInterval) {
        nextTakeoverReadAt = uptime().addingTimeInterval(delay)
    }

    private func recordsReach(_ mark: GivenBolus) async -> Bool {
        if let last = await lastRecordedBolusId(), last == mark.bolusId || Self.precedes(mark.bolusId, last) {
            return true
        }
        let margin = config.reconcileMargin
        let earliest = mark.pumpClock > margin ? mark.pumpClock - margin : 0
        switch await searchHistory(for: mark.bolusId, acceptedAt: mark.pumpClock, notBefore: earliest) {
        case .completed, .present, .absent: return true
        case .delivering, .inconclusive: return false
        }
    }
}
