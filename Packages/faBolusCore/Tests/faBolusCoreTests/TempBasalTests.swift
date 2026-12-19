import Foundation
import Testing
@testable import faBolusCore

/// The Temp Rate screen's rules: the ranges Tandem's Mobi app offers, the stretches of the profile a temp rate
/// covers, and the percent kept between the pump's lowest basal and the basal limit over all of them.
@Suite struct TempBasalTests {
    private func segment(_ minute: Int, _ basal: Double?) -> InsulinDeliveryProfile.Segment {
        .init(startMinute: minute, basalUnitsPerHour: basal, carbRatio: nil, targetMgdl: nil, insulinSensitivity: nil)
    }

    @Test func startNeedsAChangeInsideTheRanges() {
        #expect(TempBasal.canStart(percent: 0, minutes: 15))
        #expect(TempBasal.canStart(percent: 250, minutes: 72 * 60))
        #expect(!TempBasal.canStart(percent: 100, minutes: 60))
        #expect(!TempBasal.canStart(percent: 251, minutes: 60))
        #expect(!TempBasal.canStart(percent: 50, minutes: 14))
        #expect(!TempBasal.canStart(percent: 50, minutes: 72 * 60 + 1))
        #expect(TempBasal.defaultPercent == 100 && TempBasal.defaultMinutes == 15)
    }

    @Test func theStretchesFollowTheSegmentsAcrossMidnight() {
        let profile = [segment(0, 0.8), segment(6 * 60, 1.2), segment(22 * 60, 0.5)]
        // 9 PM for 10 hours: the rest of the 6 AM segment, the 10 PM one through midnight, then tomorrow's first
        // two.
        let stretches = TempBasal.affectedSegments(profile, startMinute: 21 * 60, minutes: 10 * 60, percent: 50)
        #expect(
            stretches.map { [$0.day, $0.startMinute, $0.endMinute] } == [
                [0, 21 * 60, 22 * 60], [0, 22 * 60, 1440], [1, 0, 6 * 60], [1, 6 * 60, 7 * 60]
            ])
        #expect(stretches.map(\.adjustedUnitsPerHour) == [0.6, 0.25, 0.4, 0.6])
    }

    @Test func aProfileWithoutAMidnightSegmentRunsItsLastOneUntilItsFirst() {
        let profile = [segment(8 * 60, 1.0), segment(20 * 60, 2.0)]
        let stretches = TempBasal.affectedSegments(profile, startMinute: 7 * 60, minutes: 120, percent: 100)
        #expect(stretches.map(\.basalUnitsPerHour) == [2.0, 1.0])
        #expect(stretches.map(\.startMinute) == [7 * 60, 8 * 60])
    }

    @Test func zeroIsKeptAndTold() {
        let stretches = TempBasal.affectedSegments([segment(0, 1.0)], startMinute: 0, minutes: 60, percent: 0)
        #expect(TempBasal.adjust(percent: 0, over: stretches, basalLimitUnitsPerHour: 3).adjustment == .zero)
    }

    /// Every covered stretch counts, not only the first, as Tandem's app checks it.
    @Test func everyStretchIsKeptAboveThePumpsLowest() {
        let profile = [segment(0, 2.0), segment(60, 0.2)]
        let stretches = TempBasal.affectedSegments(profile, startMinute: 0, minutes: 120, percent: 10)
        let result = TempBasal.adjust(percent: 10, over: stretches, basalLimitUnitsPerHour: 15)
        #expect(result.percent == 50 && result.adjustment == .raisedToLowest)
    }

    @Test func everyStretchIsKeptUnderTheBasalLimit() {
        let profile = [segment(0, 1.0), segment(60, 2.0)]
        let stretches = TempBasal.affectedSegments(profile, startMinute: 0, minutes: 120, percent: 250)
        let result = TempBasal.adjust(percent: 250, over: stretches, basalLimitUnitsPerHour: 3)
        #expect(result.percent == 150 && result.adjustment == .loweredToLimit)
    }

    @Test func noPercentFitsIsSaid() {
        let profile = [segment(0, 0.15), segment(60, 3.0)]
        let stretches = TempBasal.affectedSegments(profile, startMinute: 0, minutes: 120, percent: 50)
        // 0.15 needs at least 67 %; 3.0 under a 1.5 limit needs at most 50 %.
        #expect(
            TempBasal.adjust(percent: 50, over: stretches, basalLimitUnitsPerHour: 1.5).adjustment == .noPercentFits)
    }

    @Test func aRateThatFitsIsLeftAlone() {
        let stretches = TempBasal.affectedSegments([segment(0, 1.0)], startMinute: 0, minutes: 60, percent: 120)
        let result = TempBasal.adjust(percent: 120, over: stretches, basalLimitUnitsPerHour: nil)
        #expect(result.percent == 120 && result.adjustment == .none)
    }

    /// A percent the floor or the limit would move to exactly 100% isn't moved there (it changes nothing): the
    /// rates on the other side fit, and the screen says so. Only 100% itself fitting is no fit at all.
    @Test func aPercentMovedToOneHundredPointsToTheOtherSide() {
        // 0.1 U/hr: anything under 100% would go below the floor; higher rates fit.
        let low = TempBasal.affectedSegments([segment(0, 0.1)], startMinute: 0, minutes: 60, percent: 50)
        let raised = TempBasal.adjust(percent: 50, over: low, basalLimitUnitsPerHour: 3)
        #expect(raised.percent == 50 && raised.adjustment == .otherSideOfHundred(onlyLower: false))
        // 2 U/hr under a 2 U/hr limit: anything over 100% would pass it; lower rates fit.
        let high = TempBasal.affectedSegments([segment(0, 2.0)], startMinute: 0, minutes: 60, percent: 150)
        let lowered = TempBasal.adjust(percent: 150, over: high, basalLimitUnitsPerHour: 2)
        #expect(lowered.percent == 150 && lowered.adjustment == .otherSideOfHundred(onlyLower: true))
        let fits = TempBasal.adjust(percent: 50, over: high, basalLimitUnitsPerHour: 2)
        #expect(fits.percent == 50 && fits.adjustment == .none)
        // 0.1 U/hr under a 0.1 U/hr limit: only 100% fits, which is no fit.
        #expect(TempBasal.adjust(percent: 50, over: low, basalLimitUnitsPerHour: 0.1).adjustment == .noPercentFits)
    }

    /// The floor or the limit never turns a cut into a rise, or a rise into a cut: past 100% on the side asked
    /// for, the percent is left as asked and the other side is named. On the same side it is still moved.
    @Test func aPercentIsNeverMovedAcrossOneHundred() {
        // 0.05 U/hr: the floor needs at least 200%.
        let low = TempBasal.affectedSegments([segment(0, 0.05)], startMinute: 0, minutes: 60, percent: 50)
        let cut = TempBasal.adjust(percent: 50, over: low, basalLimitUnitsPerHour: 3)
        #expect(cut.percent == 50 && cut.adjustment == .otherSideOfHundred(onlyLower: false))
        let rise = TempBasal.adjust(percent: 120, over: low, basalLimitUnitsPerHour: 3)
        #expect(rise.percent == 200 && rise.adjustment == .raisedToLowest)
        // 2 U/hr under a 1.6 U/hr limit (one read below the profile's rate): at most 80%.
        let high = TempBasal.affectedSegments([segment(0, 2.0)], startMinute: 0, minutes: 60, percent: 150)
        let over = TempBasal.adjust(percent: 150, over: high, basalLimitUnitsPerHour: 1.6)
        #expect(over.percent == 150 && over.adjustment == .otherSideOfHundred(onlyLower: true))
        let under = TempBasal.adjust(percent: 90, over: high, basalLimitUnitsPerHour: 1.6)
        #expect(under.percent == 80 && under.adjustment == .loweredToLimit)
    }

    @Test func theWordsSayWhatThePumpAnswered() {
        #expect(TempBasalCopy.started(percent: 50, minutes: 90) == "Temporary basal of 50% started for 1 h 30 min.")
        #expect(TempBasalCopy.notStarted(.alreadyRunning) == "A temporary basal is already running.")
        #expect(TempBasalCopy.notStarted(nil) == "The temporary basal didn't start.")
        #expect(TempBasalCopy.stopDetail(percent: 80, timeLeft: "25 min left") == "80% now, 25 min left.")
        // The floor is Tandem's app's, applied by faBolus to every part, not a fact stated about the pump.
        #expect(TempBasalCopy.raised(to: 20).hasPrefix("faBolus keeps every part of a temporary basal at Tandem's"))
    }
}
