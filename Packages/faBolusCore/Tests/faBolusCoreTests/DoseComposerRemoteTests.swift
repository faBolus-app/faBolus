import Foundation
import Testing

@testable import faBolusCore

/// One test per remote-dose check, each from `DoseComposer.composeRemote`.
@Suite struct DoseComposerRemoteTests {
    typealias F = DoseFixtures

    private func compose(
        _ request: RemoteDoseRequest, ledger: RemoteBolusLedger = .init(), context: DoseContext = F.context()
    ) -> RemoteDoseDecision {
        DoseComposer.composeRemote(request, ledger: ledger, context: context)
    }

    /// A ledger holding `dose`, delivered in full at `F.now`.
    private func delivered(_ dose: ComposedDose) -> RemoteBolusLedger {
        var ledger = RemoteBolusLedger()
        _ = ledger.begin(dose.request, now: F.now)
        ledger.markAccepted(dose.request.ledgerKey, bolusId: 7, now: F.now)
        ledger.markDelivering(dose.request.ledgerKey, now: F.now)
        ledger.markDelivered(dose.request.ledgerKey, units: dose.units, now: F.now)
        return ledger
    }

    // MARK: - The phone recomputes and is authoritative

    @Test(arguments: FixturePump.allCases) func carbRequestDeliversThePhonesRecompute(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(compose(F.remote(F.carbs(60, estimate: 7.25))).dose)
            #expect(dose.units == 7.25)
            #expect(dose.request.carbsGrams == 60)
            #expect(dose.request.bgMgdl == 180)
            #expect(dose.correctionGlucoseMgdl == 180)
            #expect(dose.calculatorIOBUnits == 0.5)
            #expect(!dose.usedIncludedStaleGlucose)
            #expect(dose.request.origin == .remote(peerId: "garmin", sentAt: F.now.addingTimeInterval(-3)))
        }
    }

    /// A calculated dose rounds down to the pump's 0.05 U step, never up: 23.8 g at 10 g/U is 2.38 U.
    @Test(arguments: FixturePump.allCases) func calculatedDoseRoundsDown(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(
                compose(F.remote(F.carbs(23.8, estimate: 2.35), glucose: nil), context: carbsOnly()).dose)
            #expect(dose.units == 2.35)
        }
    }

    /// Units the user dialed go to the pump as sent: no recompute and no rounding.
    @Test(arguments: FixturePump.allCases) func unitsRequestDeliversUnitsAsSent(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(compose(F.remote(.units(2.37))).dose)
            #expect(dose.units == 2.37)
            #expect(dose.request.carbsGrams == nil)
            #expect(dose.calculatorIOBUnits == nil)
            #expect(dose.correctionGlucoseMgdl == nil)
        }
    }

    /// A carbs value of zero is a correction-only dose, not a units request of nothing.
    @Test(arguments: FixturePump.allCases) func zeroCarbsIsACorrection(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(compose(F.remote(F.carbs(0, estimate: 1.25))).dose)
            #expect(dose.units == 1.25)
        }
    }

    // MARK: - Access: the only gate

    @Test(arguments: FixturePump.allCases) func remotesReadOnlyRefuses(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var access = F.openAccess
            access.remotesReadOnly = true
            #expect(
                compose(F.remote(.units(1)), context: F.context(access: access)).refusal
                    == .unavailable(.accessDenied(.remotesReadOnly)))
        }
    }

    @Test(arguments: FixturePump.allCases) func remoteBolusTurnedOffRefuses(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var access = F.openAccess
            access.garminBolusEnabled = false
            #expect(
                compose(F.remote(.units(1)), context: F.context(access: access)).refusal
                    == .unavailable(.accessDenied(.remoteBolusDisabled)))
        }
    }

    /// The phone's own read-only switch doesn't govern remotes.
    @Test(arguments: FixturePump.allCases) func phoneReadOnlyDoesNotApplyToRemotes(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var access = F.openAccess
            access.phoneReadOnly = true
            #expect(compose(F.remote(.units(1)), context: F.context(access: access)).dose != nil)
        }
    }

    @Test func aPumpThatCantTakeADoseRefuses() {
        for model in [PumpModel.mobi, .unknown] {
            var pump = F.pump()
            pump.model = model
            var access = F.openAccess
            access.capabilities = model.capabilities
            #expect(
                compose(F.remote(.units(1)), context: F.context(pump: pump, access: access)).refusal
                    == .unavailable(.accessDenied(.capabilityUnavailable)))
            // The pump's own model governs even when the access context says otherwise.
            #expect(
                compose(F.remote(.units(1)), context: F.context(pump: pump)).refusal
                    == .unavailable(.accessDenied(.capabilityUnavailable)))
            #expect(
                DoseComposer.composePhoneCorrecting(F.phone(.units(1)), context: F.context(pump: pump)).refusal
                    == .unavailable(.accessDenied(.capabilityUnavailable)))
        }
    }

    // MARK: - Freshness

    @Test(arguments: FixturePump.allCases) func requestWithoutASendTimeIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(.units(1), sentAt: nil)).refusal == .requestTooOld)
        }
    }

    @Test(arguments: FixturePump.allCases) func requestOlderThanTwoMinutesIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(.units(1), sentAt: F.now.addingTimeInterval(-121))).refusal == .requestTooOld)
            #expect(compose(F.remote(.units(1), sentAt: F.now.addingTimeInterval(-119))).dose != nil)
        }
    }

    @Test(arguments: FixturePump.allCases) func requestDatedInTheFutureIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(.units(1), sentAt: F.now.addingTimeInterval(31))).refusal == .requestTooOld)
            #expect(compose(F.remote(.units(1), sentAt: F.now.addingTimeInterval(29))).dose != nil)
        }
    }

    /// A request composed before the last bolus was sent was built on the state before it. Its stamp is the
    /// remote's clock, which may run up to 30 s fast (`futureSkewToleranceSec`), so a delivery from another
    /// surface up to 30 s before the stamp may still be after the request was made.
    @Test(arguments: FixturePump.allCases) func requestComposedBeforeTheLastDeliveryIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let sentAt = F.now.addingTimeInterval(-10)
            func compose(deliveredAt offset: TimeInterval, by peer: String = "phone") -> RemoteDoseDecision {
                self.compose(
                    F.remote(.units(1), sentAt: sentAt),
                    context: F.context(lastDeliveryAt: sentAt.addingTimeInterval(offset), lastDeliveryPeerId: peer))
            }
            #expect(compose(deliveredAt: 1).refusal == .supersededByDelivery)
            #expect(compose(deliveredAt: -29).refusal == .supersededByDelivery)
            #expect(compose(deliveredAt: -31).dose != nil)
            // The remote's own last bolus it knew of: compared exactly, so a second dose right after it goes.
            #expect(compose(deliveredAt: 1, by: "garmin").refusal == .supersededByDelivery)
            #expect(compose(deliveredAt: -1, by: "garmin").dose != nil)
        }
    }

    /// A delivery exactly the skew before the stamp doesn't supersede the request; one a moment later does.
    @Test(arguments: FixturePump.allCases) func supersessionIsStrictlyLater(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let sentAt = F.now.addingTimeInterval(-10)
            let edge = sentAt.addingTimeInterval(-RemoteRequestFreshness.futureSkewToleranceSec)
            #expect(compose(F.remote(.units(1), sentAt: sentAt), context: F.context(lastDeliveryAt: edge)).dose != nil)
            #expect(
                compose(
                    F.remote(.units(1), sentAt: sentAt),
                    context: F.context(lastDeliveryAt: edge.addingTimeInterval(0.001))
                )
                .refusal == .supersededByDelivery)
        }
    }

    // MARK: - The pump and the ledger

    /// The pump notices ride on a remote dose too, without changing it.
    @Test(arguments: FixturePump.allCases) func remoteDoseCarriesPumpNotices(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.cartridge = nil
            let dose = try #require(compose(F.remote(.units(25)), context: F.context(pump: pump)).dose)
            #expect(dose.units == 25)
            #expect(dose.notices.contains { if case .atPumpMax = $0 { true } else { false } })
            #expect(dose.notices.contains(.cartridgeStateUnknown))
        }
    }

    /// A CGM reading outside 20–600 gives no calculated dose: refused, never carbs only. A units request
    /// isn't calculated, so it goes ahead.
    @Test(arguments: FixturePump.allCases) func outOfRangeReadingRefusesACalculatedDose(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            for mgdl in [19, 601] {
                let context = F.context(pump: F.pump(glucose: mgdl))
                #expect(
                    compose(F.remote(F.carbs(60, estimate: 6), glucose: mgdl), context: context).refusal
                        == .invalidGlucose(mgdl: mgdl))
                #expect(compose(F.remote(.units(2)), context: context).dose?.units == 2)
            }
        }
    }

    /// A remote size limit that is set but isn't a usable number refuses rather than switching off.
    @Test(arguments: FixturePump.allCases) func unusableRemoteLimitRefuses(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            for limit in [0, -1, Double.nan] {
                #expect(compose(F.remote(.units(1)), context: F.context(remoteSizeLimitUnits: limit)).refusal != nil)
            }
        }
    }

    @Test(arguments: FixturePump.allCases) func pumpNotConnectedRefuses(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.link = .authenticating
            #expect(
                compose(F.remote(.units(1)), context: F.context(pump: pump)).refusal == .unavailable(.pumpNotLinked))
        }
    }

    @Test(arguments: FixturePump.allCases) func cartridgeLoadingRefuses(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.cartridge = F.observed(CartridgeLoadState(rawValue: 1), age: 2)
            #expect(compose(F.remote(.units(1)), context: F.context(pump: pump)).refusal == .unavailable(.noCartridge))
        }
    }

    /// An unread cartridge state allows the bolus, with a notice; the pump refuses without a cartridge.
    @Test(arguments: FixturePump.allCases) func cartridgeUnknownDeliversWithANotice(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.cartridge = nil
            let dose = try #require(compose(F.remote(.units(1)), context: F.context(pump: pump)).dose)
            #expect(dose.notices.contains(.cartridgeStateUnknown))
            #expect(compose(F.remote(.units(1))).dose?.notices.contains(.cartridgeStateUnknown) == false)
        }
    }

    @Test(arguments: FixturePump.allCases) func ledgerBlockRefuses(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let since = F.now.addingTimeInterval(-600)
            #expect(
                compose(F.remote(.units(1)), context: F.context(bolusBlock: .unknownOutcome(since: since))).refusal
                    == .blocked(.unknownOutcome(since: since)))
            #expect(
                compose(F.remote(.units(1)), context: F.context(bolusBlock: .bolusInProgress)).refusal
                    == .unavailable(.bolusInFlight))
        }
    }

    /// A resent request is answered from the ledger before any check, so the remote gets the first
    /// request's outcome back even when the resend would now fail a check: here it is late, remotes are
    /// read-only, and the delivered bolus has raised IOB enough to change the recompute.
    @Test(arguments: FixturePump.allCases) func resentRequestGetsItsRecordedOutcome(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let request = F.remote(F.carbs(60, estimate: 7.25))
            let ledger = delivered(try #require(compose(request).dose))

            var pump = F.pump()
            pump.insulinOnBoard = F.observed(7.75, age: 1)
            var access = F.openAccess
            access.remotesReadOnly = true
            let later = F.context(pump: pump, access: access, now: F.now.addingTimeInterval(300))
            #expect(
                compose(request, ledger: ledger, context: later)
                    == .alreadyRecorded(.delivered(units: 7.25)))
        }
    }

    /// A request the ledger holds as refused, before it became an entry, gets that refusal again, never a
    /// dose, even where it would now deliver.
    @Test(arguments: FixturePump.allCases) func aRequestRefusedBeforeGetsTheSameRefusal(_ pump: FixturePump) throws {
        DoseFixtures.$under.withValue(pump) {
            let request = F.remote(.units(1))
            #expect(compose(request).dose != nil)
            var ledger = RemoteBolusLedger()
            ledger.recordRemoteRefusal(request.ledgerKey, reason: "Pump not connected.", now: F.now)
            #expect(compose(request, ledger: ledger).refusal == .refusedBefore("Pump not connected."))
        }
    }

    /// The same request ID for a different dose is refused, never replayed or delivered.
    @Test(arguments: FixturePump.allCases) func requestIdReusedForADifferentDoseIsRefused(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let first = try #require(compose(F.remote(.units(1))).dose)
            var ledger = RemoteBolusLedger()
            _ = ledger.begin(first.request, now: F.now)
            #expect(compose(F.remote(.units(2)), ledger: ledger).refusal == .requestIdReused)
            #expect(compose(F.remote(F.carbs(60, estimate: 7.25)), ledger: ledger).refusal == .requestIdReused)
            #expect(compose(F.remote(.units(1)), ledger: ledger) == .alreadyRecorded(.requested))
        }
    }

    /// The remote missed the outcome and the user sent the same dose again under a new request ID: refused
    /// while the delivery is recent, so it isn't given twice.
    @Test(arguments: FixturePump.allCases) func sameDoseJustDeliveredUnderANewIdIsRefused(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let ledger = delivered(try #require(compose(F.remote(.units(2))).dose))
            let resend = F.remote(.units(2), id: "watch-2")
            #expect(compose(resend, ledger: ledger).refusal == .recentlyDelivered)
            // A different dose, or the same one once the window has passed, goes ahead.
            #expect(compose(F.remote(.units(2.5), id: "watch-2"), ledger: ledger).dose != nil)
            let later = F.now.addingTimeInterval(RemoteBolusLedger.recentDuplicateWindowSec + 1)
            #expect(
                compose(
                    F.remote(.units(2), sentAt: later.addingTimeInterval(-3), id: "watch-2"), ledger: ledger,
                    context: F.context(now: later)
                ).dose != nil)
        }
    }

    /// After a carb bolus the IOB rises and the recompute for the same carbs drops. A resend under a new ID
    /// is still the same request, recognized by what the remote sent, and refused.
    @Test(arguments: FixturePump.allCases) func sameCarbDoseResentAfterItRaisedIOBIsRefused(_ pump: FixturePump) throws
    {
        try DoseFixtures.$under.withValue(pump) {
            let ledger = delivered(try #require(compose(F.remote(F.carbs(60, estimate: 7.25))).dose))
            var pump = F.pump()
            pump.insulinOnBoard = F.observed(7.75, age: 1)
            pump.bolusCalculator = F.observed(F.settings(reportedIOB: 7.75), age: 1)
            pump.cgm = pump.glucose
            // 60 g at 180 with 7.75 U on board: the correction is gone, 6.00 U.
            let resend = F.remote(F.carbs(60, estimate: 6), id: "watch-2")
            #expect(compose(resend, ledger: ledger, context: F.context(pump: pump)).refusal == .recentlyDelivered)
            #expect(compose(resend, context: F.context(pump: pump)).dose?.units == 6)
        }
    }

    /// A remote request can't claim the phone's surface or peer.
    @Test(arguments: FixturePump.allCases) func requestNamingThePhoneIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var request = F.remote(.units(1))
            request.surface = .phoneUI
            #expect(compose(request).refusal == .notARemote)
            request = F.remote(.units(1))
            request.peerId = DoseRequest.Origin.phonePeerId
            #expect(compose(request).refusal == .notARemote)
        }
    }

    // MARK: - Calculator requests

    @Test(arguments: FixturePump.allCases) func carbRequestWithoutAnEstimateIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(F.carbs(60, estimate: nil))).refusal == .missingEstimate)
            #expect(compose(F.remote(F.carbs(60, estimate: .nan))).refusal == .missingEstimate)
        }
    }

    @Test(arguments: FixturePump.allCases) func estimateMoreThanATenthOffIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.36))).refusal
                    == .doseChanged(estimateUnits: 7.36, doseUnits: 7.25)
            )
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.14))).refusal
                    == .doseChanged(estimateUnits: 7.14, doseUnits: 7.25)
            )
            // Exactly 0.10 U apart is within the limit, either way.
            #expect(compose(F.remote(F.carbs(60, estimate: 7.35))).dose?.units == 7.25)
            #expect(compose(F.remote(F.carbs(60, estimate: 7.15))).dose?.units == 7.25)
        }
    }

    /// The calculator inputs have to be read for this attempt: a reading from before the attempt
    /// started is refused even inside its window.
    @Test(arguments: FixturePump.allCases) func inputsReadBeforeTheAttemptAreRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            for reading in [PumpState.Reading.insulinOnBoard, .bolusCalculator] {
                var pump = F.pump()
                let before = F.requestedAt.addingTimeInterval(-1)
                if reading == .insulinOnBoard {
                    pump.insulinOnBoard = Observed(0.5, measuredAt: before, receivedAt: before)
                } else {
                    pump.bolusCalculator = Observed(F.settings, measuredAt: before, receivedAt: before)
                    pump.cgm = pump.glucose
                }
                #expect(
                    compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).refusal
                        == .pumpSettingsNotVerified)
            }
        }
    }

    /// Received for this attempt but measured outside its window is refused too.
    @Test(arguments: FixturePump.allCases) func inputsOutsideTheirWindowAreRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.insulinOnBoard = Observed(
                0.5, measuredAt: F.now.addingTimeInterval(-3600), receivedAt: F.now)
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).refusal
                    == .pumpSettingsNotVerified)
        }
    }

    /// Without the calculator reply's own IOB the cross-check can't run, so IOB isn't verified.
    @Test(arguments: FixturePump.allCases) func iobWithoutTheCrossCheckIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.bolusCalculator = F.observed(F.settings(reportedIOB: nil), age: 2)
            pump.cgm = pump.glucose
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).refusal
                    == .pumpSettingsNotVerified)
        }
    }

    @Test(arguments: FixturePump.allCases) func settingsNeverReadAreRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.bolusCalculator = nil
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).refusal
                    == .pumpSettingsNotVerified)
            pump = F.pump()
            pump.insulinOnBoard = nil
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).refusal
                    == .pumpSettingsNotVerified)
        }
    }

    /// The pump's calculator rejects a target outside 40–400 when correcting; the phone refuses rather
    /// than send its zero.
    @Test(arguments: FixturePump.allCases) func settingsTheCalculatorRejectsAreRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.bolusCalculator = F.observed(
                F.settings(target: 30), age: 2)
            pump.cgm = pump.glucose
            #expect(
                compose(F.remote(F.carbs(60, estimate: 0)), context: F.context(pump: pump)).refusal
                    == .pumpSettingsUnusable)
        }
    }

    // MARK: - Stale glucose

    private func staleGlucose(age: TimeInterval = 10 * 60) -> DoseContext {
        F.context(pump: F.pump(glucose: 180, glucoseAge: age))
    }

    private func carbsOnly() -> DoseContext { F.context(pump: F.pump(glucose: nil)) }

    /// Without the user asking to include it, a stale reading drops out: the dose is carbs only.
    @Test(arguments: FixturePump.allCases) func staleGlucoseIsLeftOutUnlessIncluded(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(compose(F.remote(F.carbs(60, estimate: 6)), context: staleGlucose()).dose)
            #expect(dose.units == 6)
            #expect(dose.correctionGlucoseMgdl == nil)
            #expect(compose(F.remote(F.carbs(60, estimate: 7.25)), context: staleGlucose()).refusal != nil)
        }
    }

    @Test(arguments: FixturePump.allCases) func includedStaleGlucoseIsUsedWhenItMatches(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(
                compose(F.remote(F.carbs(60, estimate: 7.25), includeStale: true), context: staleGlucose()).dose)
            #expect(dose.units == 7.25)
            #expect(dose.correctionGlucoseMgdl == 180)
            #expect(dose.usedIncludedStaleGlucose)
        }
    }

    /// The stale reading must be the one the remote estimated from.
    @Test(arguments: FixturePump.allCases) func includedStaleGlucoseThatDoesntMatchIsLeftOut(_ pump: FixturePump) throws
    {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(
                compose(F.remote(F.carbs(60, estimate: 6), glucose: 170, includeStale: true), context: staleGlucose())
                    .dose)
            #expect(dose.correctionGlucoseMgdl == nil)
            #expect(!dose.usedIncludedStaleGlucose)
        }
    }

    /// A reading older than 15 minutes is never included.
    @Test(arguments: FixturePump.allCases) func includedStaleGlucoseOlderThanTheLimitIsLeftOut(_ pump: FixturePump)
        throws
    {
        try DoseFixtures.$under.withValue(pump) {
            let context = staleGlucose(age: 30 * 60)
            let dose = try #require(
                compose(F.remote(F.carbs(60, estimate: 6), includeStale: true), context: context).dose)
            #expect(dose.correctionGlucoseMgdl == nil)
        }
    }

    /// A fresh reading always wins, whatever the remote estimated from or asked to include.
    @Test(arguments: FixturePump.allCases) func freshGlucoseIsUsedOverTheRemotesValue(_ pump: FixturePump) throws {
        try DoseFixtures.$under.withValue(pump) {
            let dose = try #require(
                compose(F.remote(F.carbs(60, estimate: 7.25), glucose: 170, includeStale: true)).dose)
            #expect(dose.correctionGlucoseMgdl == 180)
            #expect(!dose.usedIncludedStaleGlucose)
        }
    }

    // MARK: - Limits

    @Test(arguments: FixturePump.allCases) func belowThePumpsMinimumIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(.units(0.04))).refusal == .unavailable(.belowMinimum(0.05)))
            #expect(compose(F.remote(.units(0.05))).dose != nil)
            #expect(compose(F.remote(.units(0))).refusal == .nothingToDeliver)
        }
    }

    @Test(arguments: FixturePump.allCases) func aboveThePumpsKnownMaxIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(.units(25.05))).refusal == .unavailable(.aboveMax(25)))
            #expect(compose(F.remote(.units(25))).dose != nil)
        }
    }

    /// With the max unread, the app adds no limit of its own and the request goes to the pump. A Mobi's
    /// model takes at most 25 U whatever its setting, so above that it is refused there.
    @Test(arguments: FixturePump.allCases) func maxUnknownGoesToThePump(_ model: FixturePump) throws {
        try DoseFixtures.$under.withValue(model) {
            var pump = F.pump()
            pump.bolusCalculator = nil
            let context = F.context(pump: pump)
            if model == .mobi {
                #expect(compose(F.remote(.units(40)), context: context).refusal == .unavailable(.aboveMax(25)))
                #expect(compose(F.remote(.units(25)), context: context).dose?.units == 25)
                return
            }
            let dose = try #require(compose(F.remote(.units(40)), context: context).dose)
            #expect(dose.units == 40)
        }
    }

    @Test(arguments: FixturePump.allCases) func aboveTheRemoteSizeLimitIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let context = F.context(remoteSizeLimitUnits: 5)
            #expect(compose(F.remote(.units(5.05)), context: context).refusal == .aboveRemoteLimit(5))
            #expect(compose(F.remote(.units(5)), context: context).dose != nil)
            #expect(compose(F.remote(F.carbs(60, estimate: 7.25)), context: context).refusal == .aboveRemoteLimit(5))
        }
    }

    // MARK: - Malformed requests

    @Test(arguments: FixturePump.allCases) func requestWithNoAmountIsRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(compose(F.remote(nil)).refusal == .noDoseSpecified)
        }
    }

    @Test(arguments: FixturePump.allCases) func amountsThatArentNumbersAreRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            for bad in [Double.nan, .infinity, -1] {
                #expect(compose(F.remote(.units(bad))).refusal == .invalidAmount)
                #expect(compose(F.remote(F.carbs(bad, estimate: 1))).refusal == .invalidAmount)
            }
        }
    }

    // MARK: - The two IOB readings

    /// Right after a bolus the IOB reading can lag the calculator reply's own IOB. When they disagree by
    /// more than a step, IOB isn't verified and a remote carb request is refused.
    @Test(arguments: FixturePump.allCases) func disagreeingIOBReadingsAreRefused(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var pump = F.pump()
            pump.bolusCalculator = F.observed(
                F.settings(target: 110, reportedIOB: 1.5),
                age: 2)
            pump.cgm = pump.glucose
            #expect(
                compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).refusal
                    == .pumpSettingsNotVerified)
            // Within a step they agree.
            pump.bolusCalculator = F.observed(
                F.settings(target: 110, reportedIOB: 0.55),
                age: 2)
            pump.cgm = pump.glucose
            #expect(compose(F.remote(F.carbs(60, estimate: 7.25)), context: F.context(pump: pump)).dose?.units == 7.25)
        }
    }
}
