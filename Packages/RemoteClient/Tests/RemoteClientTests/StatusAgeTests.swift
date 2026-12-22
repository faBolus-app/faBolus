import RemoteProtocol
import Testing

@testable import RemoteClient

@Suite struct StatusAgeTests {
    /// A value ages from when it was measured, by the phone's view when it sent it plus the time since.
    @Test func aValueAgesFromItsMeasurement() {
        let held = ReceivedStatus(status(glucoseAge: 60), at: time(0))
        #expect(held.age(of: start - 60, now: time(0)) == 60)
        #expect(held.age(of: start - 60, now: time(300)) == 360)
    }

    /// Neither clock can make it look newer: this one set back still ages by uptime, the phone's running fast
    /// or slow doesn't count, and a message held on its way is as old as it is.
    @Test func noClockMakesAValueLookNewer() {
        let held = ReceivedStatus(status(), at: time(0))
        #expect(held.age(of: start - 60, now: time(-3600, uptime: 600)) == 660)
        // The phone's clock an hour ahead: its own view stands.
        let fast = ReceivedStatus(status(sentAt: start + 3600), at: time(0))
        #expect(fast.age(of: start + 3600 - 60, now: time(120)) == 180)
        // Held for ten minutes on its way.
        let late = ReceivedStatus(status(), at: time(600))
        #expect(late.age(of: start - 60, now: time(600)) == 660)
    }

    /// The remote slept: the wall clock and the uptime clock both kept counting.
    @Test func sleepCounts() {
        let f = facts(status(glucoseAge: 0), at: 3600)
        #expect(f.glucoseIsStale)
        #expect(!f.staleReadingIncludable)
    }

    @Test func anOlderStatusNeverReplacesANewerOne() {
        var held = ReceivedStatus(status(mgdl: 150, sentAt: start), at: time(0))
        expect(!held.accept(status(mgdl: 90, sentAt: start - 40), at: time(1)))
        #expect(held.payload.glucose?.value.mgdl == 150)
        expect(held.accept(status(mgdl: 160, sentAt: start + 5), at: time(6)))
        // The phone's clock was an hour fast and has been put right.
        var ahead = ReceivedStatus(status(sentAt: start + 3600), at: time(0))
        expect(ahead.accept(status(mgdl: 99, sentAt: start + 5), at: time(5)))
    }

    /// The stamp on a request is the phone's time, never ahead of it: the smallest recent difference counts.
    @Test func requestsAreStampedByThePhonesClock() {
        var held = ReceivedStatus(status(sentAt: start - 100), at: time(3))
        expect(held.accept(status(sentAt: start - 90), at: time(10)))
        #expect(held.phoneNow(time(20)) == start - 80)
    }

    /// Either clock set anew: the next status alone says how they stand, so a request isn't dated in the phone's
    /// future, which it would refuse.
    @Test func aClockSetAnewIsBelievedAtOnce() {
        var held = ReceivedStatus(status(sentAt: start + 120), at: time(0, uptime: 0))
        expect(held.accept(status(sentAt: start + 420), at: time(420, uptime: 300)))
        #expect(held.phoneNow(time(430, uptime: 310)) == start + 430, "this one was two minutes slow, and set right")
        var phone = ReceivedStatus(status(sentAt: start), at: time(0))
        expect(phone.accept(status(sentAt: start + 240), at: time(300)))
        #expect(phone.phoneNow(time(300)) == start + 240, "the phone's was set back a minute")
    }

    /// A window of 0 counts nothing as current, as on the phone; a missing config does the same.
    @Test func noWindowMeansNothingIsCurrent() {
        var f = facts(status())
        #expect(!f.glucoseIsStale)
        f.config?.glucoseStaleMinutes = 0
        #expect(f.glucoseIsStale)
        f.config = nil
        #expect(f.glucoseIsStale && f.calculator == nil)
    }
}

@Suite struct PhoneContactTests {
    private func connected() -> PhoneContact {
        var c = PhoneContact()
        c.connectionChanged(true)
        return c
    }

    @Test func itPollsAtOnceThenRarelyUnlessWatched() {
        var c = connected()
        expect(c.pollDue(watched: false, now: time(0)))
        c.pollSent(now: time(0))
        c.heard(answers: true, now: time(0))
        expect(!c.pollDue(watched: true, now: time(14)))
        expect(c.pollDue(watched: true, now: time(15)))
        expect(!c.pollDue(watched: false, now: time(299)))
        expect(c.pollDue(watched: false, now: time(300)))
    }

    /// Unanswered polls back off and never stop.
    @Test func missedPollsBackOff() {
        var c = connected()
        var sent: [Int] = []
        for s in 0..<600 where c.pollDue(watched: true, now: time(s)) {
            c.pollSent(now: time(s))
            sent.append(s)
        }
        #expect(sent.prefix(4) == [0, 30, 90, 210])
        #expect(zip(sent, sent.dropFirst()).allSatisfy { $1 - $0 <= 120 })
    }

    @Test func aConnectionAloneIsntAnAnswer() {
        var c = connected()
        #expect(!c.isLive(now: time(0)))
        c.heard(answers: true, now: time(0))
        #expect(c.isLive(now: time(60)) && !c.isLive(now: time(61)))
        c.connectionChanged(false)
        #expect(!c.isLive(now: time(1)))
    }

    @Test func messagesOneWayOnlyAreNoticed() {
        var c = connected()
        for s in [0, 10, 20, 30] { c.asked(now: time(s)) }
        c.heard(answers: true, now: time(40))
        #expect(!c.isOneWay(now: time(40)), "not yet long enough")
        c.heard(answers: true, now: time(50))
        #expect(c.isOneWay(now: time(50)))
        c.answered()
        #expect(!c.isOneWay(now: time(50)))
    }
}
