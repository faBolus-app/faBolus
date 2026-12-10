import Foundation
import Testing
#if canImport(UserNotifications)
import UserNotifications
#endif
import faBolusCore

@testable import Alerts

/// The missed-meal notice: posted only when the user turned it on, at Loop's level, under one identifier so
/// a newer one replaces it, and withdrawn everywhere when addressed or expired.
@Suite struct MissedMealAlertTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func notice(fireDate: Date? = nil, expiresIn: TimeInterval = 4 * 3600) -> MissedMealNotice {
        MissedMealNotice(
            mealStart: t0.addingTimeInterval(-40 * 60), estimatedCarbs: 35, fireDate: fireDate,
            expiresAt: t0.addingTimeInterval(expiresIn))
    }

    func engine(on: Bool = true) -> AlertEngine {
        var policy = AlertPolicy()
        policy.setOn(on, for: .missedMeal)
        var engine = AlertEngine(policy: policy)
        engine.handle(.launched(LedgerView(entries: [], unreadable: false), pumpPaired: false), now: t0)
        return engine
    }

    func posts(_ pending: [AlertEngine.Pending]) -> [AlertRequest] {
        pending.compactMap { if case .post(let r) = $0.effect { return r } else { return nil } }
    }

    func withdrawals(_ pending: [AlertEngine.Pending]) -> [String] {
        pending.flatMap { if case .withdraw(let ids) = $0.effect { return ids } else { return [] } }
    }

    @Test func itIsPostedAtTheStandardLevelWhenTurnedOn() throws {
        var engine = engine()
        let request = try #require(posts(engine.handle(.missedMeal(notice()), now: t0)).first)
        #expect(request.identifier == AlertEngine.missedMealId)
        #expect(request.category == .missedMeal && request.level == .active)
        #expect(request.title == "Possible missed meal")
        #expect(engine.active(now: t0).map(\.category) == [.missedMeal])
    }

    @Test func nothingIsPostedWhileItIsOff() {
        var engine = engine(on: false)
        #expect(posts(engine.handle(.missedMeal(notice()), now: t0)).isEmpty)
        #expect(engine.active(now: t0).isEmpty)
    }

    @Test func addressingItWithdrawsIt() {
        var engine = engine()
        engine.handle(.missedMeal(notice()), now: t0)
        let pending = engine.handle(.missedMeal(nil), now: t0 + 60)
        #expect(withdrawals(pending) == [AlertEngine.missedMealId])
        #expect(engine.active(now: t0 + 60).isEmpty)
    }

    @Test func itGoesWhenItExpires() {
        var engine = engine()
        engine.handle(.missedMeal(notice(expiresIn: 600)), now: t0)
        let pending = engine.handle(.tick, now: t0 + 601)
        #expect(withdrawals(pending) == [AlertEngine.missedMealId])
        #expect(engine.state.missedMeal == nil)
    }

    @Test func anExpiredNoticeIsNeverPosted() {
        var engine = engine()
        #expect(posts(engine.handle(.missedMeal(notice(expiresIn: -1)), now: t0)).isEmpty)
    }

    /// Loop delays a notice while an autobolus finishes; the delay rides on the fire date.
    @Test func aDelayedNoticeCarriesItsFireDate() throws {
        var engine = engine()
        let request = try #require(posts(engine.handle(.missedMeal(notice(fireDate: t0 + 120)), now: t0)).first)
        #expect(request.fireDate == t0 + 120)
    }

    @Test func turningItOffDropsTheHeldNotice() {
        var engine = engine()
        engine.handle(.missedMeal(notice()), now: t0)
        var off = engine.policy
        off.setOn(false, for: .missedMeal)
        engine.handle(.policy(off), now: t0 + 60)
        var on = off
        on.setOn(true, for: .missedMeal)
        #expect(posts(engine.handle(.policy(on), now: t0 + 120)).isEmpty)
        #expect(engine.state.missedMeal == nil)
    }

    @Test func itSurvivesARelaunch() throws {
        var engine = engine()
        engine.handle(.missedMeal(notice()), now: t0)
        let saved = try JSONDecoder().decode(AlertEngine.State.self, from: JSONEncoder().encode(engine.state))
        #expect(saved.missedMeal == notice())
    }
}

/// How a missed-meal notice's answers map: Bolus or a tap open the bolus screen, Dismiss or a swipe set it
/// aside, and nothing else counts.
@Suite struct MissedMealResponseTests {
    typealias C = AlertNotificationCategories
    let category = NotificationBroker.Category.missedMeal.rawValue

    @Test func bolusAndATapOpenTheBolusScreen() {
        #expect(C.missedMealResponse(actionIdentifier: C.missedMealBolusAction, categoryIdentifier: category) == .bolus)
        #expect(
            C.missedMealResponse(actionIdentifier: C.defaultActionIdentifier, categoryIdentifier: category) == .bolus)
    }

    @Test func dismissAndASwipeSetItAside() {
        #expect(
            C.missedMealResponse(actionIdentifier: C.missedMealDismissAction, categoryIdentifier: category) == .dismiss)
        #expect(
            C.missedMealResponse(actionIdentifier: C.dismissActionIdentifier, categoryIdentifier: category) == .dismiss)
    }

    @Test func anotherCategorysResponseIsntOne() {
        #expect(
            C.missedMealResponse(actionIdentifier: C.dismissActionIdentifier, categoryIdentifier: "pumpAlert") == nil)
        #expect(C.missedMealResponse(actionIdentifier: C.clearAction, categoryIdentifier: category) == nil)
    }

    #if canImport(UserNotifications)
    /// The plain strings are iOS's own identifiers.
    @Test func theIdentifiersAreIOSs() {
        #expect(C.defaultActionIdentifier == UNNotificationDefaultActionIdentifier)
        #expect(C.dismissActionIdentifier == UNNotificationDismissActionIdentifier)
    }
    #endif
}
