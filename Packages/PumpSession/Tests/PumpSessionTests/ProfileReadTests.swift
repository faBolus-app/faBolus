import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing
import faBolusCore

@testable import PumpSession

/// The active insulin delivery profile is read whole (ProfileStatus, IDPSettings, then each IDPSegment from
/// index 0), kept per pump unit, and read again only when something says it changed: a profile notice, an
/// active-profile notice that names another profile, a calculator snapshot that disagrees with it, or a
/// profile edit in the pump's history.
@MainActor
@Suite struct ProfileReadTests {
    static let threeSegments = ScriptedProfile(
        id: 2, name: "Weekday",
        segments: [
            .init(startMinute: 0, basalMilliunitsPerHour: 700, carbRatioMilli: 12_000, isf: 45),
            .init(startMinute: 6 * 60, basalMilliunitsPerHour: 900, carbRatioMilli: 8_000, isf: 35),
            .init(startMinute: 21 * 60, basalMilliunitsPerHour: 650, carbRatioMilli: 12_000, isf: 50)
        ])

    /// API 3.4: no class evidence, so the profile reads are ordinary untested reads, as on any t:slim once
    /// TandemKit no longer counts the T-1 sweep's empty-cargo rejections against them.
    func heldRig(_ profile: ScriptedProfile = threeSegments, record: PumpSessionRecord? = nil) async -> Rig {
        let rig = Rig(
            record: record,
            configure: {
                $0.unsupportedReads = []
                $0.apiVersion = (3, 4)
                $0.profiles = [profile]
            })
        await rig.startHeld()
        await rig.run(for: 2)
        return rig
    }

    func count(_ rig: Rig, _ type: (some Message).Type) -> Int { rig.pump.arrivals(of: type).count }

    @Test func aConnectionReadsTheWholeActiveProfile() async throws {
        let rig = await heldRig()
        #expect(count(rig, ProfileStatusRequest.self) == 1)
        #expect(count(rig, IDPSettingsRequest.self) == 1)
        #expect(count(rig, IDPSegmentRequest.self) == 3)
        let profile = try #require(await rig.session.state.profile?.value)
        #expect(profile.profileID == 2 && profile.name == "Weekday")
        #expect(profile.segments.map(\.startMinute) == [0, 360, 1260])
        #expect(profile.segments.map(\.carbRatio) == [12, 8, 12])
        #expect(profile.segments.map(\.insulinSensitivity) == [45, 35, 50])
        #expect(profile.segments.map(\.basalUnitsPerHour) == [0.7, 0.9, 0.65])
        #expect(rig.store.load()?.profiles.values.first?.profile.segments.count == 3)
    }

    @Test func segmentsAreAskedForFromIndexZero() async {
        let rig = await heldRig()
        let indexes = rig.pump.arrivals(of: IDPSegmentRequest.self).map { Int($0.cargo[1]) }
        #expect(indexes == [0, 1, 2])
    }

    @Test func theSegmentInEffectFollowsThePumpsClockNotThePhones() async throws {
        let rig = await heldRig()
        let profile = try #require(await rig.session.state.profile?.value)
        // The scripted pump's clock is its own wall clock; whatever the phone's zone, 07:00 by the pump's day
        // falls in the 06:00 segment.
        let now = rig.clock.date
        let minute = profile.pumpMinuteOfDay(at: now)
        let toSeven = Double((7 * 60 - minute + 24 * 60) % (24 * 60)) * 60
        #expect(profile.segment(at: now.addingTimeInterval(toSeven))?.startMinute == 360)
    }

    @Test func anUnsetFieldStaysNil() async throws {
        var profile = Self.threeSegments
        profile.segments[1].statusBits = 31 & ~8
        let rig = await heldRig(profile)
        let read = try #require(await rig.session.state.profile?.value)
        #expect(read.segments[1].insulinSensitivity == nil)
        #expect(read.segments[1].carbRatio == 8)
    }

    @Test func anActiveProfileNoticeForTheSameProfileReadsOnlyProfileStatus() async {
        let rig = await heldRig()
        rig.transport.qualifyingEvents(.activeProfileSegmentChange)
        await rig.run(for: 2)
        #expect(count(rig, ProfileStatusRequest.self) == 2)
        #expect(count(rig, IDPSettingsRequest.self) == 1)
    }

    @Test func aSwitchToAnotherProfileReadsIt() async throws {
        let rig = await heldRig()
        var other = Self.threeSegments
        other.id = 5
        other.name = "Weekend"
        rig.pump.profiles = [other, Self.threeSegments]
        rig.transport.qualifyingEvents(.activeProfileSegmentChange)
        await rig.run(for: 2)
        #expect(count(rig, IDPSettingsRequest.self) == 2)
        #expect(await rig.session.state.profile?.value.name == "Weekend")
    }

    @Test func aProfileNoticeReadsTheWholeProfileOnceTheEditsGoQuiet() async {
        let rig = await heldRig()
        rig.transport.qualifyingEvents(.profileChange)
        await rig.run(for: 20, step: 1)
        rig.transport.qualifyingEvents(.profileChange)
        await rig.run(for: 30, step: 1)
        // The second notice moved the wait on: nothing yet.
        #expect(count(rig, IDPSettingsRequest.self) == 1)
        await rig.run(for: 20, step: 1)
        #expect(count(rig, IDPSettingsRequest.self) == 2)
        #expect(count(rig, IDPSegmentRequest.self) == 6)
    }

    @Test func aSnapshotThatDisagreesReadsTheProfileAgainAtMostEveryHalfHour() async {
        let rig = await heldRig()
        // The snapshot's correction factor isn't the kept segment's: the profile changed unnoticed.
        rig.pump.correctionFactor = 99
        await rig.run(for: 5 * 60, step: 5)
        let afterFirst = count(rig, IDPSettingsRequest.self)
        #expect(afterFirst == 2)
        // Still differing (the pump's own profile wasn't edited): no read again within half an hour.
        await rig.run(for: 20 * 60, step: 10)
        #expect(count(rig, IDPSettingsRequest.self) == afterFirst)
    }

    @Test func aReconnectWithTheKeptProfileReadsOnlyProfileStatus() async throws {
        let first = await heldRig()
        let record = try #require(first.store.load())
        let second = await heldRig(record: record)
        #expect(count(second, ProfileStatusRequest.self) == 1)
        #expect(count(second, IDPSettingsRequest.self) == 0)
        #expect(await second.session.state.profile?.value.segments.count == 3)
    }

    @Test func aReplyTheReadCantFollowEndsTheChainAndItIsAskedAgainLater() async {
        // A profile that names no segments: nothing the read can keep.
        var broken = Self.threeSegments
        broken.segments = []
        let rig = Rig(
            configure: {
                $0.unsupportedReads = []
                $0.apiVersion = (3, 4)
                $0.profiles = [broken]
            })
        await rig.startHeld()
        await rig.run(for: 2)
        #expect(await rig.session.state.profile == nil)
        #expect(await rig.session.profileReading.inFlight == nil)
        // The pump's profile is fixed; the retry after the wait reads it.
        rig.pump.profiles = [Self.threeSegments]
        await rig.run(for: ProfileReading.retryAfterFailure + 60, step: 30)
        #expect(await rig.session.state.profile?.value.segments.count == 3)
    }

    /// A read that failed waits half an hour to try again by itself, but a new connection asks at once.
    @Test func aNewConnectionAsksAtOnceEvenWhileARetryWaits() {
        var reading = ProfileReading()
        let t0 = Uptime(seconds: 0)
        reading.ask(.full, notBefore: t0.addingTimeInterval(ProfileReading.retryAfterFailure))
        reading.ask(.status, notBefore: t0)
        #expect(reading.wantAt == t0 && reading.want == .full)
    }

    /// Another ask during a burst of edits doesn't cut the wait for quiet short.
    @Test func anotherAskWaitsForTheEditsToGoQuiet() {
        var reading = ProfileReading()
        let t0 = Uptime(seconds: 0)
        reading.askAfterEdit(now: t0)
        reading.ask(.status, notBefore: t0.addingTimeInterval(5))
        #expect(reading.wantAt == t0.addingTimeInterval(ProfileReading.editQuiet) && reading.want == .full)
    }
}
