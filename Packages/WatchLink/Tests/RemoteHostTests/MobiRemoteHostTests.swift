import Foundation
import RemoteProtocol
import Testing

@testable import RemoteHost
@testable import faBolusCore

/// The watch on a Mobi: its words, its CGM caution, the extended bolus it may ask for and see running, and
/// clearing an unknown outcome from the watch beside a fresh read of the pump.
@MainActor
@Suite struct MobiRemoteHostTests {
    static let now = HostRig.now
    static let mobiSupport = PumpSupport(
        connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi], remoteDelivers: [.tslimX2, .mobi])

    static func observed<V>(_ v: V, age: TimeInterval) -> Observed<V> {
        Observed(v, measuredAt: now.addingTimeInterval(-age), receivedAt: now)
    }

    static func mobi(support: PumpSupport = mobiSupport) -> PumpState {
        var p = PumpState()
        p.link = .connected
        p.model = .mobi
        p.support = support
        p.apiVersion = observed(PumpAPIVersion(major: 3, minor: 8), age: 60)
        p.cartridge = observed(CartridgeLoadState(rawValue: 5), age: 2)
        return p
    }

    static func tslim() -> PumpState {
        var p = PumpState()
        p.link = .connected
        p.model = .tslimX2
        p.support = .thisBuild
        p.cartridge = observed(CartridgeLoadState(rawValue: 5), age: 2)
        return p
    }

    static func access(_ pump: PumpState, enabled: Bool = true) -> AccessPolicy.AccessContext {
        AccessPolicy.AccessContext(
            phoneReadOnly: false, remotesReadOnly: false, capabilities: pump.capabilities, garminBolusEnabled: enabled)
    }

    static func status(
        _ pump: PumpState, block: BolusBlock? = nil, extended: RemoteBolusLedger.Entry? = nil,
        watchHandles: Bool = true
    ) -> StatusPayload {
        StatusComposer.compose(
            StatusInputs(
                pump: pump, glucoseProvenance: .pump, access: access(pump), bolusBlock: block, alerts: [],
                lastAutoCorrection: nil, configRevision: "0123456789abcdef", remoteSizeLimitUnits: nil, now: now,
                extendedInFlight: extended, watchHandlesNoScreenPump: watchHandles))
    }

    /// An extended bolus of 4 U, 2 U of it over 2 hours, delivering since 10 minutes ago.
    static func extendedEntry(outcome delivering: Bool = true) -> RemoteBolusLedger.Entry {
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(
            id: "ext-1", origin: .remote(peerId: "garmin", sentAt: now),
            shape: .extended(
                nowUnits: 2, laterUnits: 2, duration: 7200), carbsGrams: 40, bgMgdl: nil)
        let started = now.addingTimeInterval(-600)
        _ = ledger.begin(request, usedIncludedStaleBG: false, now: started)
        _ = ledger.markAccepted(request.ledgerKey, bolusId: 12, pumpKey: "p", pumpClock: nil, now: started)
        _ = ledger.markDelivering(request.ledgerKey, now: started)
        if !delivering { _ = ledger.markDelivered(request.ledgerKey, units: 4, now: now) }
        return ledger.entry(request.ledgerKey)!
    }

    /// The ledger with `extendedEntry`'s bolus in its later part: its now part ended, having delivered 2 U.
    static func laterPartLedger() -> RemoteBolusLedger {
        var ledger = RemoteBolusLedger()
        let entry = extendedEntry()
        _ = ledger.begin(entry.request, usedIncludedStaleBG: false, now: now.addingTimeInterval(-600))
        _ = ledger.markAccepted(entry.key, bolusId: 12, pumpKey: "p", pumpClock: nil, now: now.addingTimeInterval(-600))
        _ = ledger.markDelivering(entry.key, now: now.addingTimeInterval(-600))
        _ = ledger.markLaterPart(entry.key, nowDelivered: 2, now: now.addingTimeInterval(-480))
        return ledger
    }

    static func review(read age: TimeInterval = 5) -> UnknownOutcomeReview {
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(
            id: "u-1", origin: .remote(peerId: "garmin", sentAt: now), shape: .now(units: 4), carbsGrams: 40,
            bgMgdl: nil)
        _ = ledger.begin(request, usedIncludedStaleBG: false, now: now.addingTimeInterval(-700))
        _ = ledger.markAccepted(request.ledgerKey, bolusId: 9, pumpKey: "p", pumpClock: nil, now: now)
        _ = ledger.markUnknown(request.ledgerKey, now: now.addingTimeInterval(-600))
        let last = DoseEntry(startDate: now.addingTimeInterval(-640), programmedUnits: 4, deliveredUnits: 4)
        return UnknownOutcomeReview(
            outcomes: [ledger.entry(request.ledgerKey)!],
            pump: PumpRecordsReview(lastBolus: last, insulinOnBoardUnits: 3.6, readAt: now.addingTimeInterval(-age)))
    }

    // MARK: - The status

    @Test func aMobiIsAPumpWithNoScreenToTheWatch() {
        #expect(Self.status(Self.mobi()).noPumpScreen)
        #expect(!Self.status(Self.tslim()).noPumpScreen)
        #expect(!Self.status(PumpState()).noPumpScreen, "not identified yet: the generic words")
    }

    /// A Mobi's reading goes to the watch checked from its calculator snapshot, as the phone checks it.
    @Test func aMobiReadingIsCheckedFromItsSnapshot() {
        var pump = Self.mobi()
        pump.glucose = Self.observed(PumpGlucose(mgdl: 142, trend: nil), age: 60)
        #expect(Self.status(pump).glucose?.value.caution == .notRead)
        pump.bolusCalculator = Self.observed(
            BolusCalculatorSettings(
                carbRatio: 10, correctionFactor: 40, targetMgdl: 110, maxBolusUnits: 25, glucoseAutoFillAllowed: true,
                reading: .init(mgdl: 142, measuredAt: Self.now.addingTimeInterval(-60))),
            age: 5)
        #expect(Self.status(pump).glucose?.value.caution == nil)
        pump.bolusCalculator?.value.glucoseAutoFillAllowed = false
        #expect(Self.status(pump).glucose?.value.caution == .autoFillOff)
    }

    /// `pump` with a current CGM reading of 142 the pump raises no caution on, and a calculator reply whose own
    /// reading is `reading` (none when nil).
    static func checkable(
        _ pump: PumpState, shownAge: TimeInterval = 60, reading: (mgdl: Int, age: TimeInterval)?
    ) -> PumpState {
        var p = pump
        p.glucose = observed(PumpGlucose(mgdl: 142, trend: nil), age: shownAge)
        p.cgmDisplay = observed(PumpCGMDisplay(state: .noError, checkBG: false), age: 5)
        p.bolusCalculator = observed(
            BolusCalculatorSettings(
                carbRatio: 10, correctionFactor: 40, targetMgdl: 110, maxBolusUnits: 25, glucoseAutoFillAllowed: true,
                reading: reading.map { .init(mgdl: $0.mgdl, measuredAt: now.addingTimeInterval(-$0.age)) }),
            age: 5)
        return p
    }

    /// The phone corrects from the calculator reply's reading, not the latest CGM reading the status shows:
    /// while that one is missing or past the glucose window, the watch is told the reading can't be checked
    /// (and doses carbs only), rather than offer a correction the phone would drop.
    @Test(arguments: [true, false]) func theWatchCorrectsOnlyWhereThePhoneWould(_ isMobi: Bool) {
        let pump = isMobi ? Self.mobi() : Self.tslim()
        let fresh = Self.checkable(pump, reading: (142, 60))
        #expect(Self.status(fresh).glucose?.value.caution == nil)
        let none = Self.checkable(pump, reading: nil)
        #expect(Self.status(none).glucose?.value.caution == .notRead)
        let old = Self.checkable(pump, reading: (150, 20 * 60))
        #expect(Self.status(old).glucose?.value.caution == .notRead)
        // Both stale, young enough to include, and the same reading: the phone may still include it at the
        // user's word, so the watch still offers to.
        let bothStale = Self.checkable(pump, shownAge: 10 * 60, reading: (142, 10 * 60))
        #expect(Self.status(bothStale).glucose?.value.caution == nil)
        let staleDiffering = Self.checkable(pump, shownAge: 10 * 60, reading: (150, 12 * 60))
        #expect(Self.status(staleDiffering).glucose?.value.caution == .notRead)
        // The same number from an earlier reading isn't the reading the phone would include.
        let sameNumberEarlier = Self.checkable(pump, shownAge: 10 * 60, reading: (142, 14 * 60))
        #expect(Self.status(sameNumberEarlier).glucose?.value.caution == .notRead)
        // One reading placed a moment apart through the two anchors is still the same reading.
        let placedApart = Self.checkable(pump, shownAge: 10 * 60, reading: (142, 10 * 60 + 20))
        #expect(Self.status(placedApart).glucose?.value.caution == nil)
        let notTheSame = Self.checkable(pump, shownAge: 10 * 60, reading: (142, 10 * 60 + 40))
        #expect(Self.status(notTheSame).glucose?.value.caution == .notRead)
    }

    /// A reading from the backup CGM is its own correction reading: no calculator reading is asked of it.
    @Test(arguments: [true, false]) func aBackupReadingIsntCheckedAgainstTheCalculator(_ isMobi: Bool) {
        var pump = Self.checkable(isMobi ? Self.mobi() : Self.tslim(), reading: nil)
        pump.glucose?.source = .glucoseSource(id: "dexcom")
        #expect(Self.status(pump).glucose?.value.caution == nil)
    }

    /// The watch is sent the units the phone's dashboard shows: none on a Mobi whose gauge says empty.
    @Test func anEmptyMobiCartridgeIsZeroOnTheWatch() {
        var mobi = Self.mobi()
        mobi.reservoirUnits = Self.observed(12, age: 30)
        mobi.cartridgeGauge = Self.observed(.empty, age: 30)
        #expect(Self.status(mobi).reservoirMilliunits?.value == 0)
        // Past its window the level goes with the gauge read beside it: still none.
        mobi.reservoirUnits = Self.observed(12, age: 20 * 60)
        mobi.cartridgeGauge = Self.observed(.empty, age: 20 * 60)
        #expect(Self.status(mobi).reservoirMilliunits?.value == 0)
        mobi.reservoirUnits = Self.observed(12, age: 30)
        mobi.cartridgeGauge = Self.observed(.low, age: 30)
        #expect(Self.status(mobi).reservoirMilliunits?.value == 12000)
        // A t:slim's gauge isn't read for low or empty: its level stands.
        var tslim = Self.tslim()
        tslim.reservoirUnits = Self.observed(12, age: 30)
        tslim.cartridgeGauge = Self.observed(.empty, age: 30)
        #expect(Self.status(tslim).reservoirMilliunits?.value == 12000)
    }

    @Test func aMobiOffersTheWatchAnExtendedBolusAndATslimNever() {
        #expect(Self.status(Self.mobi()).extendedOffer == ExtendedBolusOffer(longestSeconds: 7200, stepMilliunits: 50))
        var off = Self.mobi()
        off.controlIQ = Self.observed(ControlIQStatus(isEnabled: false, activity: .normal), age: 30)
        #expect(Self.status(off).extendedOffer?.longestSeconds == 28_800)
        #expect(Self.status(Self.tslim()).extendedOffer == nil)
        // Not while the watch may not bolus.
        let pump = Self.mobi()
        let disabled = StatusComposer.compose(
            StatusInputs(
                pump: pump, glucoseProvenance: .pump, access: Self.access(pump, enabled: false), bolusBlock: nil,
                alerts: [], lastAutoCorrection: nil, configRevision: "0123456789abcdef", remoteSizeLimitUnits: nil,
                now: Self.now))
        #expect(disabled.extendedOffer == nil)
    }

    /// A watch app that hasn't said it handles a pump with no screen is shown a Mobi as bolused from the phone
    /// only; a t:slim is shown to it as before.
    @Test func aWatchThatDoesntHandleANoScreenPumpIsShownItAsPhoneOnly() {
        #expect(Self.status(Self.mobi(), watchHandles: false).bolusBlock == .remoteBolusNotOffered)
        #expect(Self.status(Self.tslim(), watchHandles: false).bolusBlock == nil)
    }

    /// The watch's poll says whether it handles one, and the host's status follows it.
    @Test func thePollSaysWhetherTheWatchHandlesANoScreenPump() async {
        let rig = HostRig()
        await rig.services.set(state: Self.mobi())
        await rig.start()
        await rig.receive(fixture: "poll-empty")
        try? await Task.sleep(for: .milliseconds(50))
        await rig.settle()
        #expect(rig.transport.statuses.last?.bolusBlock == .remoteBolusNotOffered)
        await rig.receive(fixture: "poll-no-screen-pump")
        try? await Task.sleep(for: .milliseconds(50))
        await rig.settle()
        #expect(rig.transport.statuses.last?.bolusBlock == nil)
    }

    @Test func aPumpTheBuildBolusesOnlyFromThePhoneSaysSo() {
        let phoneOnly = PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi])
        #expect(Self.status(Self.mobi(support: phoneOnly)).bolusBlock == .remoteBolusNotOffered)
        #expect(Self.status(Self.mobi()).bolusBlock == nil)
    }

    @Test func anUnknownOutcomeIsReviewableOnAMobiOnly() {
        let unknown = BolusBlock.unknownOutcome(since: Self.now)
        let mobi = Self.status(Self.mobi(), block: unknown)
        #expect(mobi.bolusBlock == .outcomeUnknown && mobi.unknownReviewable)
        let tslim = Self.status(Self.tslim(), block: unknown)
        #expect(tslim.bolusBlock == .outcomeUnknown && !tslim.unknownReviewable)
        #expect(!Self.status(Self.mobi(), block: .bolusInProgress).unknownReviewable)
    }

    @Test func anExtendedBolusShowsAsGoingThroughItsLaterPart() throws {
        // The later part: the pump's bolus status no longer names it.
        let later = try #require(Self.status(Self.mobi(), extended: Self.extendedEntry()).activeBolus)
        #expect(later.requestedMilliunits == 4000)
        #expect(later.extended == ExtendedPart(laterMilliunits: 2000, durationSeconds: 7200))
        #expect(later.startedAt == GoldenFixtures.now - 600)
        // The now part: its progress and start from the pump's bolus status.
        var pump = Self.mobi()
        let nowPart = DoseEntry(
            startDate: Self.now.addingTimeInterval(-30), programmedUnits: 2, deliveredUnits: 0.5, syncIdentifier: "12")
        pump.bolusState = Self.observed(.inProgress(nowPart), age: 1)
        let running = try #require(Self.status(pump, extended: Self.extendedEntry()).activeBolus)
        #expect(running.requestedMilliunits == 4000 && running.deliveredMilliunits == 500)
        #expect(running.startedAt == GoldenFixtures.now - 30)
        // Another bolus running is that one's progress, never the extended one's.
        var other = Self.mobi()
        let standard = DoseEntry(
            startDate: Self.now.addingTimeInterval(-10), programmedUnits: 1, deliveredUnits: 0.2, syncIdentifier: "13")
        other.bolusState = Self.observed(.inProgress(standard), age: 1)
        // Another bolus running beside the later part is the active one, the later part beside it.
        let beside = Self.status(other, extended: Self.extendedEntry())
        #expect(
            beside.activeBolus
                == ActiveBolus(requestedMilliunits: 1000, deliveredMilliunits: 200, startedAt: GoldenFixtures.now - 10))
        #expect(
            beside.laterPart
                == LaterPart(laterMilliunits: 2000, durationSeconds: 7200, startedAt: GoldenFixtures.now - 600))
        // Finished: nothing going.
        #expect(Self.status(Self.mobi(), extended: Self.extendedEntry(outcome: false)).activeBolus == nil)
    }

    /// During a later part running alone the watch may start a bolus all now where the phone would, with the
    /// later part shown going and cancellable; a second extended bolus isn't offered, as the phone refuses it.
    @Test func aLaterPartAloneAllowsABolusAllNowButNoSecondExtended() throws {
        let ledger = Self.laterPartLedger()
        let entry = try #require(ledger.laterParts.first)
        let status = Self.status(Self.mobi(), block: ledger.block, extended: entry)
        #expect(status.bolusBlock == nil)
        #expect(status.activeBolus?.extended == ExtendedPart(laterMilliunits: 2000, durationSeconds: 7200))
        #expect(status.extendedOffer == nil)
        // Before its now part ends, nothing may start beside it.
        let nowPart = Self.status(Self.mobi(), block: .bolusInProgress, extended: Self.extendedEntry())
        #expect(nowPart.bolusBlock == .bolusInProgress && nowPart.extendedOffer == nil)
    }

    // MARK: - The words

    @Test func anUnknownOutcomeOnAMobiPointsBackToFaBolus() async {
        let rig = HostRig()
        await rig.services.set(state: Self.mobi())
        await rig.services.set(decision: .alreadyRecorded(.unknown(since: Self.now)))
        await rig.start()
        await rig.receive(bolus("m-1"))
        let message = rig.transport.outcomes.last?.message
        #expect(message == PumpWording(.mobi).unknownOutcomeOnRemote)
        #expect(message?.contains("faBolus") == true)
    }

    // MARK: - The extended request

    @Test func theWatchsSplitReachesTheComposer() async {
        let rig = HostRig()
        await rig.services.set(state: Self.mobi())
        await rig.start()
        await rig.receive(fixture: "bolus-carbs-extended")
        let composed = await rig.services.composed.last
        #expect(
            composed?.extended
                == RemoteDoseRequest.Extended(choice: .init(nowPercent: 50, duration: 7200), nowUnits: 3, laterUnits: 3)
        )
    }

    // MARK: - Reviewing and clearing an unknown outcome

    private func unknownRig(review: UnknownOutcomeReview? = review(), settings: RemoteSettings = HostRig.settings())
        async -> HostRig
    {
        let rig = HostRig(settings: settings)
        await rig.services.set(state: Self.mobi())
        await rig.services.set(block: .unknownOutcome(since: Self.now))
        await rig.services.set(reviewReads: [review])
        await rig.start()
        return rig
    }

    private func reviews(_ rig: HostRig) -> [UnknownReviewPayload] {
        rig.transport.messages.compactMap { if case .unknownReview(let p) = $0 { p } else { nil } }
    }

    private func clears(_ rig: HostRig) -> [ClearUnknownResultPayload] {
        rig.transport.messages.compactMap { if case .clearUnknownResult(let p) = $0 { p } else { nil } }
    }

    @Test func theWatchReviewsThenClearsWhatItSaw() async throws {
        let rig = await unknownRig()
        await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
        let sent = try #require(reviews(rig).last)
        guard case .review(let shown) = sent.answer else {
            Issue.record("no review: \(sent.answer)")
            return
        }
        #expect(shown.outcomes == [.init(requestedMilliunits: 4000, at: GoldenFixtures.now - 600)])
        #expect(
            shown.lastBolus == .init(requestedMilliunits: 4000, deliveredMilliunits: 4000, at: GoldenFixtures.now - 640)
        )
        #expect(shown.insulinOnBoardMilliunits == 3600 && shown.readAt == GoldenFixtures.now - 5)

        await rig.receive(.clearUnknown(.init(requestId: "c-1", reviewId: "r-1")))
        #expect(clears(rig).last?.result == .cleared)
        #expect(await rig.services.cleared == [Self.review()])
        // A repeat of either is answered as before: no second read, no second clear.
        await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
        await rig.receive(.clearUnknown(.init(requestId: "c-1", reviewId: "r-1")))
        #expect(await rig.services.reviewsRead == 1)
        #expect(await rig.services.cleared.count == 1)
        #expect(reviews(rig).last == sent)
    }

    @Test func aClearOfAReviewThePhoneDoesntHoldOrTooOldIsStale() async {
        let rig = await unknownRig()
        await rig.receive(.clearUnknown(.init(requestId: "c-1", reviewId: "never-sent")))
        #expect(clears(rig).last?.result == .stale)
        #expect(await rig.services.cleared.isEmpty)
        // The app refuses a read over two minutes old.
        await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
        await rig.services.set(clearAnswer: false)
        await rig.receive(.clearUnknown(.init(requestId: "c-2", reviewId: "r-1")))
        #expect(clears(rig).last?.result == .stale)
    }

    @Test func aWatchThatMayNotBolusClearsNothing() async {
        for settings in [HostRig.settings(readOnly: true), HostRig.settings(enabled: false)] {
            let rig = await unknownRig(settings: settings)
            await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
            await rig.receive(.clearUnknown(.init(requestId: "c-1", reviewId: "r-1")))
            #expect(clears(rig).last?.result == .refused)
            #expect(await rig.services.cleared.isEmpty)
        }
    }

    @Test func aLastBolusWhoseAmountWasntReadIsNoReview() async {
        let full = Self.review()
        let unread = UnknownOutcomeReview(
            outcomes: full.outcomes,
            pump: PumpRecordsReview(
                lastBolus: DoseEntry(startDate: Self.now.addingTimeInterval(-640), programmedUnits: 4),
                insulinOnBoardUnits: 3.6, readAt: full.pump.readAt))
        let rig = await unknownRig(review: unread)
        await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
        #expect(reviews(rig).last?.answer == .none(.pumpNotRead))
    }

    /// The pump still running one of them: nothing to clear, and the watch offers its Cancel instead.
    @Test func aBolusStillRunningIsNotReviewedForClearing() async {
        let full = Self.review()
        let running = UnknownOutcomeReview(
            outcomes: full.outcomes,
            pump: PumpRecordsReview(
                lastBolus: full.pump.lastBolus, insulinOnBoardUnits: 3.6, runningBolusIds: [9],
                readAt: full.pump.readAt))
        let rig = await unknownRig(review: running)
        await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
        #expect(reviews(rig).last?.answer == .none(.bolusRunning))
        await rig.receive(.clearUnknown(.init(requestId: "c-1", reviewId: "r-1")))
        #expect(clears(rig).last?.result == .stale)
        #expect(await rig.services.cleared.isEmpty)
    }

    /// An extended bolus's later part, as the pump last recorded it, goes beside its last bolus.
    @Test func theLastExtendedPartIsShown() async throws {
        let full = Self.review()
        let later = DoseEntry(
            startDate: Self.now.addingTimeInterval(-7400), endDate: Self.now.addingTimeInterval(-200),
            programmedUnits: 3, deliveredUnits: 3)
        let withLater = UnknownOutcomeReview(
            outcomes: full.outcomes,
            pump: PumpRecordsReview(
                lastBolus: full.pump.lastBolus, lastExtendedBolus: later, insulinOnBoardUnits: 3.6,
                readAt: full.pump.readAt))
        let rig = await unknownRig(review: withLater)
        await rig.receive(.reviewUnknown(.init(requestId: "r-1")))
        guard case .review(let shown)? = reviews(rig).last?.answer else {
            Issue.record("no review")
            return
        }
        #expect(
            shown.lastExtended
                == .init(requestedMilliunits: 3000, deliveredMilliunits: 3000, at: GoldenFixtures.now - 200))
    }

    @Test func noReviewSaysWhy() async {
        // Unread pump.
        let unread = await unknownRig(review: nil)
        await unread.receive(.reviewUnknown(.init(requestId: "r-1")))
        #expect(reviews(unread).last?.answer == .none(.pumpNotRead))
        // A t:slim is checked on the pump.
        let tslim = await unknownRig()
        await tslim.services.set(state: Self.tslim())
        await tslim.receive(.reviewUnknown(.init(requestId: "r-2")))
        #expect(reviews(tslim).last?.answer == .none(.checkOnPump))
        await tslim.receive(.clearUnknown(.init(requestId: "c-2", reviewId: "r-2")))
        #expect(clears(tslim).last?.result == .refused)
        // Nothing blocking.
        let clear = await unknownRig()
        await clear.services.set(block: nil)
        await clear.receive(.reviewUnknown(.init(requestId: "r-3")))
        #expect(reviews(clear).last?.answer == .none(.nothingToReview))
        #expect(await clear.services.reviewsRead == 0)
    }
}
