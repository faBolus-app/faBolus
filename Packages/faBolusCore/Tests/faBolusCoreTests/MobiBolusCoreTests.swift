import Foundation
import Testing

@testable import faBolusCore

/// A bolus on a pump with no screen: the extended bolus a Mobi is offered and a t:slim never is, a Mobi
/// reading checked from its calculator snapshot, the phone as the only surface that boluses one for now, and the
/// unknown outcome its records settle.
@Suite struct MobiBolusCoreTests {
    typealias F = DoseFixtures

    private static let mobiSupport = PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi])
    private static let api38 = PumpAPIVersion(major: 3, minor: 8)

    // MARK: - Capabilities

    @Test func onlyAMobiIsOfferedAnExtendedBolusAndClearsAnUnknownOutcomeInTheApp() {
        let mobi = PumpCapabilities.derive(
            model: .mobi, apiVersion: Self.api38, features: [], support: Self.mobiSupport)
        #expect(mobi.supportsExtendedBolus)
        #expect(mobi.unknownOutcome == .pumpRecordsThenClearInApp)
        // A support that names no remote for a Mobi keeps its bolus on the phone.
        #expect(mobi.canDeliverBolus && !mobi.offersRemoteBolus)
        // This build's remotes take a Mobi, though nothing delivers to one until the build does.
        #expect(PumpSupport.thisBuild.remoteDelivers == PumpSupport.thisBuild.delivers)
        let remotes = PumpCapabilities.derive(
            model: .mobi, apiVersion: Self.api38, features: [],
            support: PumpSupport(
                connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi],
                remoteDelivers: PumpSupport.thisBuild.remoteDelivers.union([.mobi])))
        #expect(remotes.offersRemoteBolus)

        let tslim = PumpCapabilities.derive(model: .tslimX2, apiVersion: nil, features: [])
        #expect(!tslim.supportsExtendedBolus)
        #expect(tslim.unknownOutcome == .historyOrCheckOnPump)
        #expect(tslim.offersRemoteBolus)
        #expect(!GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability(in: tslim))

        // The app's build delivers to a Mobi, extended or not (the owner's decision of 2026-12-16).
        let shipped = PumpCapabilities.derive(model: .mobi, apiVersion: Self.api38, features: [])
        #expect(GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability(in: shipped))
        #expect(GatedPumpWrite.deliverBolus.hasRequiredCapability(in: shipped))
        // Outside Tandem's window a supported Mobi takes neither.
        let tooNew = PumpCapabilities.derive(
            model: .mobi, apiVersion: PumpAPIVersion(major: 4, minor: 0), features: [], support: Self.mobiSupport)
        #expect(!GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability(in: tooNew))
    }

    @Test func remoteDeliversIsNeverWiderThanDeliversAndOldSavesTakeTheDefault() throws {
        let support = PumpSupport(connects: [.tslimX2], delivers: [.tslimX2], remoteDelivers: [.tslimX2, .mobi])
        #expect(support.remoteDelivers == [.tslimX2])
        let old = Data(#"{"connects":["tslimX2","mobi"],"delivers":["tslimX2","mobi"]}"#.utf8)
        let decoded = try JSONDecoder().decode(PumpSupport.self, from: old)
        #expect(decoded.remoteDelivers == [.tslimX2])
        #expect(try JSONDecoder().decode(PumpSupport.self, from: JSONEncoder().encode(support)) == support)
    }

    // MARK: - The rules

    @Test func theSwitchShowsOnlyForFoodThatCanBeSpread() {
        // Half the food over 2 hours must be 0.1 to 15 U/h, and half at least 0.05 U.
        #expect(!ExtendedBolus.isOffered(foodUnits: 0.35))
        #expect(ExtendedBolus.isOffered(foodUnits: 0.4))
        #expect(ExtendedBolus.isOffered(foodUnits: 60))
        #expect(!ExtendedBolus.isOffered(foodUnits: 60.5))
        #expect(!ExtendedBolus.isOffered(foodUnits: 0))
        #expect(!ExtendedBolus.isOffered(foodUnits: .nan))
    }

    @Test func theDurationFollowsTheLaterRateAndControlIQ() {
        // 8 hours with Control-IQ off; 2 hours with it on or not read.
        #expect(ExtendedBolus.durationRange(laterUnits: 3, controlIQEnabled: false) == 900...28_800)
        #expect(ExtendedBolus.durationRange(laterUnits: 3, controlIQEnabled: true) == 900...7200)
        #expect(ExtendedBolus.durationRange(laterUnits: 3, controlIQEnabled: nil) == 900...7200)
        // No slower than 0.1 U/h: 0.05 U over at most 30 minutes.
        #expect(ExtendedBolus.durationRange(laterUnits: 0.05, controlIQEnabled: false) == 900...1800)
        // No faster than 15 U/h: 10 U over at least 40 minutes.
        #expect(ExtendedBolus.durationRange(laterUnits: 10, controlIQEnabled: false)?.lowerBound == 2400)
        #expect(
            ExtendedBolus.durationOptions(laterUnits: 3, controlIQEnabled: nil) == [
                900, 1800, 2700, 3600, 4500, 5400, 6300, 7200
            ])
    }

    @Test func theCorrectionGoesNowAndTheFoodsShareLater() throws {
        // 7.25 U of which 6 U food: half the food later, the rest of the dose now.
        let split = try #require(
            ExtendedBolus.split(
                totalUnits: 7.25, foodUnits: 6, choice: .init(nowPercent: 50, duration: 7200), step: 0.05))
        #expect(split.laterUnits == 3)
        #expect(split.nowUnits == 4.25)
        // Nothing now is allowed, with the later part at least 0.4 U.
        let allLater = try #require(
            ExtendedBolus.split(totalUnits: 2, foodUnits: 2, choice: .init(nowPercent: 0, duration: 7200), step: 0.05))
        #expect(allLater.nowUnits == 0 && allLater.laterUnits == 2)
        #expect(
            ExtendedBolus.split(
                totalUnits: 0.3, foodUnits: 0.3, choice: .init(nowPercent: 0, duration: 900), step: 0.05)
                == nil)
        // A dose off the pump's step isn't split: the parts would lose the rest.
        #expect(
            ExtendedBolus.split(
                totalUnits: 0.52, foodUnits: 0.52, choice: .init(nowPercent: 0, duration: 900), step: 0.05)
                == nil)
        // Only the offered steps.
        #expect(
            ExtendedBolus.split(totalUnits: 6, foodUnits: 6, choice: .init(nowPercent: 55, duration: 7200), step: 0.05)
                == nil)
        #expect(
            ExtendedBolus.split(totalUnits: 6, foodUnits: 6, choice: .init(nowPercent: 100, duration: 7200), step: 0.05)
                == nil)
        #expect(
            ExtendedBolus.nowPercentOptions(
                totalUnits: 6, foodUnits: 6, duration: 7200, step: 0.05, controlIQEnabled: nil)
                == [0, 10, 20, 30, 40, 50, 60, 70, 80, 90])
    }

    // MARK: - The phone's dose

    private func mobi<T>(_ body: () throws -> T) rethrows -> T { try F.$under.withValue(.mobi, operation: body) }

    private func entry(_ units: Double, extended: ExtendedBolus.Choice?) -> PhoneDoseEntry {
        PhoneDoseEntry(id: "phone-1", amount: .units(units), extended: extended)
    }

    @Test func aMobiTakesAnExtendedBolusFromThePhone() throws {
        try mobi {
            let decision = DoseComposer.composePhone(entry(6, extended: .initial), context: F.context())
            let dose = try #require(decision.dose)
            #expect(dose.request.shape == .extended(nowUnits: 3, laterUnits: 3, duration: 7200))
            #expect(dose.units == 6)
            // All now, the same dose goes as a normal bolus.
            #expect(
                DoseComposer.composePhone(entry(6, extended: nil), context: F.context()).dose?.request.shape
                    == .now(units: 6))
        }
    }

    @Test func aTslimNeverTakesAnExtendedBolus() throws {
        let decision = DoseComposer.composePhone(entry(6, extended: .initial), context: F.context())
        #expect(decision.refusal == .extendedBolus(.notOffered))
        let six = try #require(DoseComposer.composePhone(entry(6, extended: nil), context: F.context()).dose)
        #expect(DoseComposer.extendedOffer(for: six, context: F.context()) == nil)
    }

    /// A correction is never spread: a correction alone has no food to extend, and a calculator dose the user
    /// edited spreads at most the calculator's food share; what's above it (their own insulin) goes now.
    @Test func aCorrectionIsNeverSpread() throws {
        try mobi {
            // 0 g at 250 mg/dL: (250 - 110) / 40 - 0.5 IOB = 3 U, all correction.
            let correction = PhoneDoseEntry(
                id: "phone-1",
                amount: .calculator(carbsGrams: 0, glucose: .typed(mgdl: 250), recommendedUnits: 3, enteredUnits: 3))
            let dose = try #require(DoseComposer.composePhone(correction, context: F.context()).dose)
            #expect(dose.extendableFoodUnits == 0)
            #expect(DoseComposer.extendedOffer(for: dose, context: F.context()) == nil)
            var spread = correction
            spread.extended = .initial
            #expect(DoseComposer.composePhone(spread, context: F.context()).refusal == .extendedBolus(.tooLittleFood))

            // 60 g at 180 mg/dL: 6 U food + 1.25 U correction = 7.25 U, edited down to 7 and up to 8: 6 U of food
            // at most is spread, half of it later.
            for (entered, now) in [(7.0, 4.0), (8.0, 5.0)] {
                let edited = PhoneDoseEntry(
                    id: "phone-1",
                    amount: .calculator(
                        carbsGrams: 60, glucose: .typed(mgdl: 180), recommendedUnits: 7.25, enteredUnits: entered),
                    extended: .initial)
                let split = try #require(DoseComposer.composePhone(edited, context: F.context()).dose)
                #expect(split.request.shape == .extended(nowUnits: now, laterUnits: 3, duration: 7200))
                #expect(split.extendableFoodUnits == 6)
            }
            // Units dialed with no calculator are all food, as they go to the pump.
            let dialed = try #require(DoseComposer.composePhone(entry(6, extended: nil), context: F.context()).dose)
            #expect(dialed.extendableFoodUnits == 6)
        }
    }

    /// The app's build offers a Mobi its extended bolus (the owner's decision of 2026-12-16).
    @Test func theAppsBuildOffersAMobiAnExtendedBolus() {
        mobi {
            var pump = F.pump()
            pump.support = .thisBuild
            let composed = DoseComposer.composePhone(entry(6, extended: .initial), context: F.context(pump: pump))
            #expect(composed.refusal == nil)
            #expect(composed.dose?.request.shape == .extended(nowUnits: 3, laterUnits: 3, duration: 7200))
        }
    }

    @Test func controlIQOnOrUnreadAllowsTwoHours() throws {
        try mobi {
            let four = ExtendedBolus.Choice(nowPercent: 50, duration: 4 * 3600)
            // Control-IQ not read: 2 hours at most.
            guard
                case .extendedBolus(.durationOutOfRange(let range))? =
                    DoseComposer.composePhone(entry(6, extended: four), context: F.context()).refusal
            else {
                Issue.record("expected the duration refused")
                return
            }
            #expect(range?.upperBound == 7200)
            var on = F.pump()
            on.controlIQ = F.observed(ControlIQStatus(isEnabled: true, activity: .normal), age: 2)
            #expect(
                DoseComposer.composePhone(entry(6, extended: four), context: F.context(pump: on)).refusal
                    == .extendedBolus(.durationOutOfRange(900...7200)))
            var off = F.pump()
            off.controlIQ = F.observed(ControlIQStatus(isEnabled: false, activity: .normal), age: 2)
            let dose = try #require(
                DoseComposer.composePhone(entry(6, extended: four), context: F.context(pump: off)).dose)
            #expect(dose.request.shape == .extended(nowUnits: 3, laterUnits: 3, duration: 4 * 3600))
        }
    }

    @Test func theReviewIsOfferedAnExtendedBolusOnlyWhereItFits() throws {
        try mobi {
            let six = try #require(DoseComposer.composePhone(entry(6, extended: nil), context: F.context()).dose)
            let offer = try #require(DoseComposer.extendedOffer(for: six, context: F.context()))
            #expect(offer.initialChoice == .initial)
            #expect(offer.longestDuration == 7200)
            #expect(offer.split(.initial)?.laterUnits == 3)
            let tiny = try #require(DoseComposer.composePhone(entry(0.3, extended: nil), context: F.context()).dose)
            #expect(DoseComposer.extendedOffer(for: tiny, context: F.context()) == nil)
            // Read-only phones are offered nothing.
            var readOnly = F.openAccess
            readOnly.phoneReadOnly = true
            #expect(DoseComposer.extendedOffer(for: six, context: F.context(access: readOnly)) == nil)
        }
    }

    // MARK: - The remotes

    @Test func aRemoteDoesntBolusAMobiItsSupportDoesntName() {
        var pump = F.pump()
        pump.model = .mobi
        pump.apiVersion = F.observed(Self.api38, age: 2)
        pump.support = Self.mobiSupport
        let access = AccessPolicy.AccessContext(
            phoneReadOnly: false, remotesReadOnly: false, capabilities: pump.capabilities, garminBolusEnabled: true,
            liveActivityBolusEnabled: true)
        for surface in [AccessPolicy.Surface.garmin, .liveActivity] {
            #expect(
                DoseComposer.availability(surface: surface, pump: pump, access: access, bolusBlock: nil)
                    == .unavailable(.accessDenied(.remoteBolusNotOffered)))
            #expect(
                AccessPolicy.evaluate(.deliverBolus, surface: surface, context: access) == .deny(.remoteBolusNotOffered)
            )
            // Cancelling and dismissing are never gated.
            #expect(AccessPolicy.evaluate(.cancelBolus, surface: surface, context: access).allowed)
        }
        #expect(DoseComposer.availability(surface: .phoneUI, pump: pump, access: access, bolusBlock: nil) == nil)
    }

    // MARK: - A Mobi's reading

    /// A Mobi sends no home-screen mirror, so its reading is checked as Tandem's Mobi app checks it: from the
    /// calculator snapshot read for the dose, with the pump's auto-fill flag on. faBolus's freshness rule
    /// still applies, which Tandem's Mobi app has none of.
    @Test func aMobiReadingCorrectsFromItsSnapshot() throws {
        try mobi {
            func pump(
                mgdl: Int = 180, readingAge: TimeInterval = 60, outOfRange: GlucoseOutOfRange? = nil,
                autoFill: Bool? = true, snapshotAge: TimeInterval = 2
            ) -> PumpState {
                var pump = F.pump(glucose: mgdl, glucoseAge: readingAge, pumpReading: true)
                var settings = F.settings
                settings.glucoseAutoFillAllowed = autoFill
                settings.reading = .init(
                    mgdl: mgdl, measuredAt: F.now.addingTimeInterval(-readingAge), outOfRange: outOfRange)
                pump.bolusCalculator = F.observed(settings, age: snapshotAge)
                // A Mobi never sends one; a state left over must not decide anything.
                pump.cgmDisplay = F.observed(PumpCGMDisplay(state: .warmingUp, checkBG: true), age: 2)
                return pump
            }
            let fresh = pump()
            #expect(fresh.glucoseCaution(cgmStateReadSince: F.requestedAt) == nil)
            #expect(
                fresh.glucoseForCorrection(thresholds: .standard, now: F.now, cgmStateReadSince: F.requestedAt)
                    == PumpGlucose(mgdl: 180, trend: nil))
            // The dose the screen corrected from it goes ahead with no caution asked.
            let composed = DoseComposer.composePhone(F.phone(F.cgmDose()), context: F.context(pump: fresh))
            if case .pumpGlucoseCaution? = composed.prompt { Issue.record("a fresh snapshot reading was cautioned") }

            // The pump's auto-fill flag off, or not said: carbs only, as Tandem's Mobi app.
            #expect(pump(autoFill: false).glucoseCaution(cgmStateReadSince: F.requestedAt) == .autoFillOff)
            #expect(pump(autoFill: nil).glucoseCaution(cgmStateReadSince: F.requestedAt) == .autoFillOff)
            // A snapshot not read for this dose can't vouch for the reading.
            #expect(pump(snapshotAge: 30).glucoseCaution(cgmStateReadSince: F.requestedAt) == .cgmStateNotRead)
            // LOW and HIGH say to check a BG.
            #expect(
                pump(mgdl: 400, outOfRange: .high).glucoseCaution(cgmStateReadSince: F.requestedAt)
                    == .outOfRange(.high))
            // A stale reading never fills a correction, though Tandem's Mobi app checks no age.
            let stale = pump(readingAge: 20 * 60)
            #expect(stale.glucoseCaution(cgmStateReadSince: F.requestedAt) == nil)
            #expect(
                stale.glucoseForCorrection(thresholds: .standard, now: F.now, cgmStateReadSince: F.requestedAt) == nil)
            // The user may choose to include a stale one only when the snapshot read for this dose vouches for it.
            let includable = pump(readingAge: 10 * 60)
            #expect(DoseComposer.includableStaleReading(F.context(pump: includable))?.value.mgdl == 180)
            #expect(DoseComposer.mayIncludeStaleReading(F.context(pump: includable)))
            #expect(
                DoseComposer.includableStaleReading(F.context(pump: pump(readingAge: 10 * 60, autoFill: false))) == nil)
            #expect(!DoseComposer.mayIncludeStaleReading(F.context(pump: pump(readingAge: 10 * 60, autoFill: false))))
            // The screen may offer it before Confirm reads the snapshot; Confirm itself never includes it unread.
            let unread = pump(readingAge: 10 * 60, snapshotAge: 30)
            #expect(DoseComposer.includableStaleReading(F.context(pump: unread)) == nil)
            #expect(DoseComposer.mayIncludeStaleReading(F.context(pump: unread)))
            // Too old to include at all.
            #expect(!DoseComposer.mayIncludeStaleReading(F.context(pump: pump(readingAge: 40 * 60))))

            // A typed BG still corrects.
            let typed = DoseComposer.composePhone(
                F.phone(
                    .calculator(carbsGrams: 60, glucose: .typed(mgdl: 180), recommendedUnits: 7.25, enteredUnits: 7.25)),
                context: F.context(pump: pump(autoFill: false)))
            if case .correction(let mgdl, _, _, _)? = typed.prompt {
                #expect(mgdl == 180)
            } else {
                #expect(typed.dose?.correctionGlucoseMgdl == 180)
            }
        }
    }

    @Test func aTslimReadingStillCorrects() {
        #expect(F.pump().glucoseCaution(cgmStateReadSince: F.requestedAt) == nil)
    }

    // MARK: - The ledger

    @Test func aBolusThePumpShowsNeverStartedStopsBlocking() {
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(id: "r", origin: .phone, shape: .now(units: 1))
        #expect(ledger.begin(request, now: F.now) == .proceed)
        ledger.markAccepted(request.ledgerKey, bolusId: 7, pumpKey: "mobi|A", now: F.now)
        ledger.markUnknown(request.ledgerKey, now: F.now)
        #expect(ledger.block != nil)
        // Another pump's records never settle it.
        let byAnother = ledger.markNeverStarted(request.ledgerKey, pumpKey: "mobi|B", now: F.now)
        #expect(!byAnother)
        let byItsOwn = ledger.markNeverStarted(request.ledgerKey, pumpKey: "mobi|A", now: F.now)
        #expect(byItsOwn)
        #expect(ledger.outcome(request.ledgerKey) == .failed(reason: RemoteBolusLedger.neverStartedReason))
        #expect(ledger.block == nil)
        // Only an unknown outcome.
        let again = ledger.markNeverStarted(request.ledgerKey, pumpKey: "mobi|A", now: F.now)
        #expect(!again)
    }

    // MARK: - Words

    @Test func aPumpWithNoScreenIsReviewedInTheAppNeverCheckedOnThePump() {
        let mobi = PumpWording(.mobi)
        #expect(mobi.clearInAppExplanation != nil)
        #expect(mobi.checkedThePump == "Review the last bolus")
        #expect(!mobi.unknownOutcomeBlock.contains("check the pump"))
        // Its unreadable record is cleared after faBolus reads the pump itself, never on the user's word.
        #expect(!mobi.checkedEveryBolusQuestion.contains("check"))
        #expect(mobi.unreadableRecordExplanation.contains("reads the pump first"))
        let tslim = PumpWording.ownScreen
        #expect(tslim.clearInAppExplanation == nil)
        #expect(tslim.checkedThePump == "I checked the pump")
        #expect(tslim.yesCheckedThePump == "Yes, I checked the pump")
    }

    @Test func durationsReadInHoursAndMinutes() {
        #expect(formatDuration(900) == "15 min")
        #expect(formatDuration(7200) == "2 h")
        #expect(formatDuration(4500) == "1 h 15 min")
    }
}
