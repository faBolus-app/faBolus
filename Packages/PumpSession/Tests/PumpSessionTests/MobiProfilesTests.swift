import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The personal profiles on a pump with no screen: every slot read whole, the bytes of each write, the reply's
/// status and status type deciding how it went, and the slots read again after each write. A t:slim is read and
/// sent none of it.
@MainActor
@Suite struct MobiProfilesTests {
    static let weekend = ScriptedProfile(
        id: 3, name: "Weekend", insulinDurationMinutes: 240, carbEntry: false,
        segments: [
            ScriptedProfile.Segment(startMinute: 0, basalMilliunitsPerHour: 650),
            ScriptedProfile.Segment(startMinute: 7 * 60, basalMilliunitsPerHour: 900, isf: 0, statusBits: 0b10111)
        ])

    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                $0.profiles = [ScriptedProfile(), Self.weekend]
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func read(_ rig: Rig) async -> Bool? {
        let session = rig.session
        return await rig.run(upTo: 60) { await session.readProfiles() }
    }

    func write(_ rig: Rig, _ write: ProfileWrite) async -> ProfileWriteResult? {
        let session = rig.session
        return await rig.run(upTo: 90) { await session.writeProfile(write) }
    }

    func profiles(_ rig: Rig) async -> [PersonalProfile] { await rig.session.state.personalProfiles?.value ?? [] }

    /// Every slot, in the pump's order, each with its settings and every segment; a field the pump marks unset
    /// reads as unset.
    @Test func everySlotIsRead() async {
        let rig = await heldRig()
        #expect(await read(rig) == true)
        let read = await profiles(rig)
        #expect(read.map(\.profileID) == [1, 3] && read.map(\.slot) == [0, 1])
        #expect(read[1].name == "Weekend" && read[1].insulinDurationMinutes == 240 && !read[1].carbEntryEnabled)
        #expect(read[1].segments.map(\.basalUnitsPerHour) == [0.65, 0.9])
        #expect(read[1].segments[1].insulinSensitivity == nil)
        #expect(rig.pump.arrivals(of: IDPSegmentRequest.self).map(\.cargo).contains([3, 1]))
    }

    /// Nothing is read for the screens until they open, and a profile notice reads the slots again only then.
    @Test func theSlotsAreReadOnlyWhileWatched() async {
        let rig = await heldRig()
        await rig.settle()
        #expect(await rig.session.state.personalProfiles == nil)
        let session = rig.session
        await rig.run(upTo: 60) { await session.watchProfiles(true) }
        #expect(await profiles(rig).count == 2)
        rig.pump.profiles[1].name = "Holiday"
        rig.transport.qualifyingEvents(.profileChange)
        await rig.run(for: 20)
        #expect(await profiles(rig).last?.name == "Holiday")
        await session.watchProfiles(false)
        let before = rig.pump.arrivals(of: ProfileStatusRequest.self).count
        rig.pump.profiles[1].name = "Away"
        rig.transport.qualifyingEvents(.profileChange)
        await rig.run(for: 5)
        #expect(await profiles(rig).last?.name == "Holiday")
        // The calculator side's own read may follow the notice later; none came for the screens.
        #expect(rig.pump.arrivals(of: ProfileStatusRequest.self).count <= before + 1)
    }

    /// A new profile is one CreateIDP of 35 bytes, with its first segment and both bolus settings marked; the read
    /// after it finds the profile the pump made.
    @Test func aNewProfileIsCreatedAndFound() async {
        let rig = await heldRig()
        _ = await read(rig)
        let first = ProfileSegmentValues(
            startMinute: 0, basalMilliunits: 700, carbRatioMilli: 12_000, targetMgdl: 110, correctionFactor: 40)
        let result = await write(
            rig, .create(name: "Travel", firstSegment: first, insulinDurationMinutes: 300, carbEntry: true))
        #expect(result?.outcome == .accepted && result?.created?.name == "Travel")
        let name = Array("Travel".utf8) + [UInt8](repeating: 0, count: 11)
        let expected =
            name + [0xE0, 0x2E, 0, 0] + [0, 0] + [0xBC, 0x02] + [110, 0] + [40, 0] + [0x2C, 0x01] + [31, 5, 0xFF, 1]
        #expect(rig.pump.arrivals(of: CreateIDPRequest.self).map(\.cargo) == [expected])
        #expect(await profiles(rig).map(\.name) == ["Weekday", "Weekend", "Travel"])
        #expect(await profiles(rig).first?.isActive == true, "a new profile isn't made active")
    }

    @Test func aCopyNamesItsSource() async {
        let rig = await heldRig()
        _ = await read(rig)
        let result = await write(rig, .duplicate(sourceID: 3, name: "Weekend 2"))
        #expect(result?.created?.segments.count == 2)
        let cargo = rig.pump.arrivals(of: CreateIDPRequest.self).first?.cargo ?? []
        #expect(cargo.count == 35 && cargo[33] == 3 && cargo[17..<33].allSatisfy { $0 == 0 } && cargo[34] == 0)
    }

    /// A status-0 reply whose status type isn't success is a refusal with its reason, and nothing changes.
    @Test(arguments: [(UInt8(1), ProfileWriteRefusal.valuesOutOfRange), (0, .invalidOperation)])
    func theStatusTypeRefusesIt(_ type: UInt8, _ reason: ProfileWriteRefusal) async {
        let rig = await heldRig { $0.profileWriteStatusType = type }
        _ = await read(rig)
        let result = await write(rig, .rename(profileID: 3, slot: 1, name: "Away"))
        #expect(result?.outcome == .refused && result?.refusal == reason)
        // The read after the refusal comes back with the result, unchanged.
        #expect(result?.after?.last?.name == "Weekend")
        #expect(await profiles(rig).last?.name == "Weekend")
    }

    @Test func renameActivateAndDelete() async {
        let rig = await heldRig()
        _ = await read(rig)
        #expect(await write(rig, .rename(profileID: 3, slot: 1, name: "Away"))?.outcome == .accepted)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).first?.cargo.prefix(6) == [3, 1, 65, 119, 97, 121])
        #expect(await profiles(rig).last?.name == "Away")
        #expect(await write(rig, .activate(profileID: 3, slot: 1))?.outcome == .accepted)
        #expect(rig.pump.arrivals(of: SetActiveIDPRequest.self).map(\.cargo) == [[3, 1]])
        #expect(await profiles(rig).map(\.profileID) == [3, 1])
        // The old active profile is in slot 1 now.
        #expect(await write(rig, .delete(profileID: 1, slot: 1))?.outcome == .accepted)
        #expect(rig.pump.arrivals(of: DeleteIDPRequest.self).map(\.cargo) == [[1, 1]])
        #expect(await profiles(rig).map(\.profileID) == [3])
    }

    /// Nothing is sent while a bolus is followed: activating or editing a profile can change delivery at once.
    @Test func nothingIsSentWhileABolusIsFollowed() async {
        let rig = await heldRig { $0.unsupportedReads = [] }
        _ = await read(rig)
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        guard case .started = await rig.session.deliver(dose) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await write(rig, .activate(profileID: 3, slot: 1))?.outcome == .notSent)
        #expect(await write(rig, .rename(profileID: 3, slot: 1, name: "Away"))?.outcome == .notSent)
        #expect(rig.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
    }

    /// A bolus asked for while an activation is out, its clock read still unanswered, is refused as the pump being
    /// busy, with nothing sent: the dose would be worked out from the profile of before it. The activation then
    /// goes, and only it reaches the pump.
    @Test func aBolusWhileAnActivationIsOutIsRefused() async {
        let rig = await heldRig()
        _ = await read(rig)
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.silent]
        let activation = Task { await session.writeProfile(.activate(profileID: 3, slot: 1)) }
        await rig.run(for: 1)
        let bolus = Task { await session.deliver(composed(1.0)) }
        await rig.run(for: 70, step: 1)
        guard case .notStarted(.pumpBusy) = await rig.value(of: bolus) else {
            Issue.record("the bolus should be refused while the activation is out")
            return
        }
        #expect(await rig.value(of: activation)?.outcome == .accepted)
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SetActiveIDPRequest.self).count == 1)
    }

    /// No bolus starts and no temp rate is sent while a profile write is out: the dose and the percent were worked
    /// out from the profile of before it.
    @Test func noBolusOrTempRateWhileAProfileWriteIsOut() async {
        let rig = await heldRig { $0.answers[MessageKey(SetActiveIDPRequest.self)] = .silent }
        _ = await read(rig)
        let session = rig.session
        let activation = Task { await session.writeProfile(.activate(profileID: 3, slot: 1)) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: SetActiveIDPRequest.self).count == 1)
        #expect(await rig.run(upTo: 5) { await session.deliver(composed(1.0)) } == .notStarted(.pumpBusy))
        #expect(await rig.run(upTo: 5) { await session.setTempBasal(percent: 120, minutes: 60).outcome } == .notSent)
        await rig.run(for: 90, step: 1)
        _ = await rig.value(of: activation)
        #expect(rig.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }

    /// A dose prepared while a profile write waits withdraws it, and reads its inputs once it has ended: nothing
    /// composed from the profile of before an activation is delivered under the one after.
    @Test func aDosePreparedWhileAnActivationWaitsWithdrawsIt() async {
        let rig = await heldRig()
        _ = await read(rig)
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.silent]
        let activation = Task { await session.writeProfile(.activate(profileID: 3, slot: 1)) }
        await rig.run(for: 1)
        let preparation = Task { await session.prepareDose() }
        await rig.run(for: 70, step: 1)
        #expect(await rig.value(of: activation)?.outcome == .notSent)
        #expect(await rig.value(of: preparation) != nil)
        #expect(rig.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
    }

    /// A second write isn't sent while one is out with its read after.
    @Test func aSecondWriteWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        _ = await read(rig)
        let session = rig.session
        let results = await rig.run(upTo: 90) {
            async let first = session.writeProfile(.rename(profileID: 3, slot: 1, name: "Away"))
            async let second = session.writeProfile(.rename(profileID: 3, slot: 1, name: "Home"))
            return await [first.outcome, second.outcome]
        }
        #expect(results?.sorted { "\($0)" < "\($1)" } == [.accepted, .notSent])
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).count == 1)
    }

    /// After a write whose read after doesn't come back, the list shown is dropped, and nothing more goes until a
    /// whole read says where each profile is: the profile made active is never deleted through the slot it had.
    @Test func afterAnUnreadWriteNothingGoesUntilTheSlotsAreReadAgain() async {
        let rig = await heldRig()
        _ = await read(rig)
        let session = rig.session
        rig.pump.answers[MessageKey(ProfileStatusRequest.self)] = .silent
        let activated = await rig.run(upTo: 400, step: 1) {
            await session.writeProfile(.activate(profileID: 3, slot: 1))
        }
        #expect(activated?.outcome == .accepted && activated?.after == nil)
        #expect(await rig.session.state.personalProfiles == nil)
        let stale = await rig.run(upTo: 400, step: 1) { await session.writeProfile(.delete(profileID: 3, slot: 1)) }
        #expect(stale?.outcome == .notSent && stale?.held == .notRead)
        rig.pump.answers[MessageKey(ProfileStatusRequest.self)] = nil
        #expect(await read(rig) == true)
        #expect(await profiles(rig).map(\.profileID) == [3, 1])
        // Read again, profile 3 is the active one, in slot 0: the old slot names another profile.
        #expect(await write(rig, .delete(profileID: 3, slot: 1))?.held == .notRead)
        #expect(rig.pump.arrivals(of: DeleteIDPRequest.self).isEmpty)
        #expect(rig.pump.profiles.map(\.id) == [3, 1])
    }

    /// A write with no read of the slots behind it reads them first, and is checked against that read.
    @Test func aWriteWithNoReadReadsTheSlotsFirst() async {
        let rig = await heldRig {
            $0.profiles = (1...6).map { ScriptedProfile(id: $0, name: "P\($0)") }
        }
        #expect(await rig.session.state.personalProfiles == nil)
        let result = await write(rig, .duplicate(sourceID: 2, name: "P7"))
        #expect(result?.outcome == .notSent && result?.held == .limit)
        #expect(rig.pump.arrivals(of: CreateIDPRequest.self).isEmpty)
        #expect(await profiles(rig).count == 6)
    }

    /// The active profile is never deleted, and a seventh profile is never asked for.
    @Test func theScreensLimitsHoldHereToo() async {
        let rig = await heldRig {
            $0.profiles = (1...6).map { ScriptedProfile(id: $0, name: "P\($0)") }
        }
        _ = await read(rig)
        #expect(await write(rig, .delete(profileID: 1, slot: 0))?.outcome == .notSent)
        #expect(await write(rig, .duplicate(sourceID: 2, name: "P7"))?.outcome == .notSent)
        #expect(rig.pump.arrivals(of: DeleteIDPRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: CreateIDPRequest.self).isEmpty)
    }

    /// A segment change sends its values with the mask of what changed, and the pump's read shows the result.
    @Test func segmentsAreAddedChangedAndDeleted() async {
        let rig = await heldRig()
        _ = await read(rig)
        let added = ProfileSegmentValues(startMinute: 12 * 60, basalMilliunits: 1_250)
        #expect(
            await write(
                rig,
                .segment(
                    profileID: 3, slot: 1, index: 0, operation: .add, values: added, fields: [.basal, .startTime]))?
                .outcome == .accepted)
        #expect(
            rig.pump.arrivals(of: SetIDPSegmentRequest.self).last?.cargo
                == [3, 1, 0, 1, 0xD0, 0x02, 0xE2, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 17])
        #expect(await profiles(rig).last?.segments.map(\.startMinute) == [0, 7 * 60, 12 * 60])
        var changed = ProfileSegmentValues(startMinute: 7 * 60, basalMilliunits: 900, correctionFactor: 45)
        changed.carbRatioMilli = 10_000
        #expect(
            await write(
                rig,
                .segment(
                    profileID: 3, slot: 1, index: 1, operation: .modify, values: changed, fields: [.correctionFactor]))?
                .outcome == .accepted)
        #expect(await profiles(rig).last?.segments[1].insulinSensitivity == 45)
        let deleted = await profiles(rig).last.map { ProfileSegmentValues($0.segments[2]) }
        #expect(
            await write(
                rig,
                .segment(
                    profileID: 3, slot: 1, index: 2, operation: .delete, values: deleted ?? added, fields: []))?
                .outcome == .accepted)
        #expect(await profiles(rig).last?.segments.count == 2)
    }

    /// A basal over 15 U/hr is sent nowhere, a new profile's first segment included, and the caller is told why.
    @Test func aBasalOver15UnitsAnHourIsntSent() async {
        let rig = await heldRig()
        _ = await read(rig)
        let over = ProfileSegmentValues(startMinute: 12 * 60, basalMilliunits: 15_001)
        let added = await write(
            rig, .segment(profileID: 3, slot: 1, index: 0, operation: .add, values: over, fields: [.basal, .startTime]))
        #expect(added?.outcome == .notSent && added?.held == .outOfRange)
        let first = ProfileSegmentValues(startMinute: 0, basalMilliunits: 15_001)
        let created = await write(
            rig, .create(name: "Travel", firstSegment: first, insulinDurationMinutes: 300, carbEntry: false))
        #expect(created?.outcome == .notSent && created?.held == .outOfRange)
        #expect(rig.pump.arrivals(of: SetIDPSegmentRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: CreateIDPRequest.self).isEmpty)
    }

    /// An edit to the active profile is what the calculator side has at once: the slot read after the write gives
    /// it, and no reply to that read puts back the profile kept from before.
    @Test func anEditToTheActiveProfileReplacesTheKeptOne() async {
        let rig = await heldRig()
        await rig.run(for: 60)
        _ = await read(rig)
        let before = await rig.session.state.profile?.value.segments.first?.basalUnitsPerHour
        #expect(before != nil && before != 1.2)
        let changed = ProfileSegmentValues(startMinute: 0, basalMilliunits: 1_200)
        let result = await write(
            rig, .segment(profileID: 1, slot: 0, index: 0, operation: .modify, values: changed, fields: [.basal]))
        #expect(result?.outcome == .accepted)
        #expect(await rig.session.state.profile?.value.segments.first?.basalUnitsPerHour == 1.2)
        await rig.run(for: 120, step: 1)
        #expect(await rig.session.state.profile?.value.segments.first?.basalUnitsPerHour == 1.2)
    }

    /// A segment deletion whose answer went missing, sent again as it was, deletes no other segment: the segment
    /// that moved into its index starts at another time, so nothing is sent.
    @Test func aRepeatedDeleteAfterALostAnswerDeletesNothingElse() async {
        let rig = await heldRig {
            $0.profiles[1].segments.append(
                ScriptedProfile.Segment(startMinute: 12 * 60, basalMilliunitsPerHour: 1_000))
            $0.nextAnswers[MessageKey(SetIDPSegmentRequest.self)] = [.actedWithoutReply]
        }
        _ = await read(rig)
        guard let weekend = await profiles(rig).last,
            let deletion = PersonalProfiles.segmentDeletion(index: 1, in: weekend)
        else {
            Issue.record("the 07:00 segment can be deleted")
            return
        }
        let first = await rig.run(upTo: 200, step: 1) { [session = rig.session] in
            await session.writeProfile(deletion)
        }
        #expect(first?.outcome == .unconfirmed)
        #expect(rig.pump.profiles[1].segments.map(\.startMinute) == [0, 12 * 60])
        let again = await write(rig, deletion)
        #expect(again?.outcome == .notSent && again?.held == .notRead)
        #expect(rig.pump.profiles[1].segments.map(\.startMinute) == [0, 12 * 60])
        #expect(rig.pump.arrivals(of: SetIDPSegmentRequest.self).count == 1)
    }

    /// Bolus settings: the duration and carbs with the mask of what changed (bit 0 and bit 2).
    @Test func bolusSettingsAreSent() async {
        let rig = await heldRig()
        _ = await read(rig)
        let result = await write(
            rig,
            .bolusSettings(
                profileID: 3, slot: 1, insulinDurationMinutes: 270, carbEntry: true,
                fields: [.insulinDuration, .carbEntry]))
        #expect(result?.outcome == .accepted)
        #expect(rig.pump.arrivals(of: SetIDPSettingsRequest.self).map(\.cargo) == [[3, 1, 0x0E, 0x01, 1, 5]])
        let weekend = await profiles(rig).last
        #expect(weekend?.insulinDurationMinutes == 270 && weekend?.carbEntryEnabled == true)
    }

    /// A t:slim's profiles are edited on its own screen: faBolus reads no slots for it and sends nothing.
    @Test func aTslimIsSentNone() async {
        let rig = await heldRig(.tslim)
        #expect(await read(rig) == false)
        #expect(await write(rig, .rename(profileID: 3, slot: 1, name: "Away"))?.outcome == .notSent)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
        #expect(await rig.session.state.personalProfiles == nil)
    }

    /// A name another profile on the pump has is sent nowhere, though the caller's list didn't have it: a copy asked
    /// for again after a lost answer would leave two of one name.
    @Test func aNameThePumpAlreadyHasIsntSent() async {
        let rig = await heldRig()
        _ = await read(rig)
        #expect(await write(rig, .duplicate(sourceID: 1, name: "Weekend"))?.held == .nameTaken)
        #expect(await write(rig, .rename(profileID: 1, slot: 0, name: "Weekend"))?.held == .nameTaken)
        let first = ProfileSegmentValues(startMinute: 0, basalMilliunits: 700)
        #expect(
            await write(
                rig, .create(name: "Weekend", firstSegment: first, insulinDurationMinutes: 300, carbEntry: false))?
                .held == .nameTaken)
        #expect(rig.pump.arrivals(of: CreateIDPRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).isEmpty)
    }

    /// A segment write is checked against the profile as just read: 16 segments at most, no two starting together, and
    /// a change only over the segment it was made from.
    @Test func aSegmentWriteIsCheckedAgainstTheRead() async {
        let rig = await heldRig {
            $0.profiles[1].segments = (0..<16).map {
                ScriptedProfile.Segment(startMinute: $0 * 60, basalMilliunitsPerHour: 650)
            }
        }
        _ = await read(rig)
        func add(_ id: Int, _ slot: Int, _ minute: Int) -> ProfileWrite {
            .segment(
                profileID: id, slot: slot, index: 0, operation: .add,
                values: ProfileSegmentValues(startMinute: minute, basalMilliunits: 700), fields: [.basal, .startTime])
        }
        #expect(await write(rig, add(3, 1, 20 * 60))?.held == .tooManySegments)
        #expect(await write(rig, add(1, 0, 0))?.held == .startTimeTaken)
        // Moved onto another segment's start.
        let read = await profiles(rig).last?.segments ?? []
        var moved = ProfileSegmentValues(read[1])
        moved.startMinute = 120
        func change(_ original: ProfileSegmentValues, to values: ProfileSegmentValues) -> ProfileWrite {
            .segment(
                profileID: 3, slot: 1, index: 1, operation: .modify, values: values, fields: [.basal, .startTime],
                original: original)
        }
        #expect(await write(rig, change(ProfileSegmentValues(read[1]), to: moved))?.held == .startTimeTaken)
        // Made from a segment that isn't the one at that index now.
        var other = ProfileSegmentValues(read[1])
        other.basalMilliunits = 500
        moved.startMinute = 61
        #expect(await write(rig, change(other, to: moved))?.held == .notRead)
        #expect(rig.pump.arrivals(of: SetIDPSegmentRequest.self).isEmpty)
        #expect(await write(rig, change(ProfileSegmentValues(read[1]), to: moved))?.outcome == .accepted)
    }

    /// A dose prepared while an activation is on its way to the pump reads nothing until that has ended: its inputs
    /// would be the profile's of before it.
    @Test func aDosePreparedWhileAnActivationIsInFlightWaitsForIt() async {
        let rig = await heldRig { $0.answers[MessageKey(SetActiveIDPRequest.self)] = .late(seconds: 10) }
        _ = await read(rig)
        let session = rig.session
        let activation = Task { await session.writeProfile(.activate(profileID: 3, slot: 1)) }
        #expect(await rig.until { !rig.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty })
        let snapshots = rig.pump.arrivals(of: BolusCalcDataSnapshotRequest.self).count
        let preparation = Task { await session.prepareDose() }
        await rig.run(for: 5)
        #expect(rig.pump.arrivals(of: BolusCalcDataSnapshotRequest.self).count == snapshots)
        await rig.run(for: 60, step: 1)
        #expect(await rig.value(of: preparation) != nil)
        #expect(await rig.value(of: activation)?.outcome == .accepted)
        #expect(rig.pump.arrivals(of: BolusCalcDataSnapshotRequest.self).count > snapshots)
    }

    /// A dose begun between the clock read and the write withdraws the write for good: it never goes once the dose is
    /// done, long after the press.
    @Test func anActivationWithdrawnForADoseNeverGoes() async {
        let rig = await heldRig()
        _ = await read(rig)
        let session = rig.session
        let clocks = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.late(seconds: 5)]
        let activation = Task { await session.writeProfile(.activate(profileID: 3, slot: 1)) }
        #expect(await rig.until { rig.pump.arrivals(of: TimeSinceResetRequest.self).count > clocks })
        await session.setPreparingDose(1)
        await rig.run(for: 10)
        #expect(await rig.value(of: activation)?.outcome == .notSent)
        await session.setPreparingDose(0)
        await rig.run(for: 120, step: 1)
        #expect(rig.pump.arrivals(of: SetActiveIDPRequest.self).isEmpty)
    }

    /// A temp rate can be ended while a profile write is out: ending one checks nothing against the profile.
    @Test func aTempRateEndsWhileAProfileWriteIsOut() async {
        let rig = await heldRig {
            $0.tempRatePercent = 150
            $0.answers[MessageKey(RenameIDPRequest.self)] = .late(seconds: 10)
        }
        _ = await read(rig)
        let session = rig.session
        let rename = Task { await session.writeProfile(.rename(profileID: 3, slot: 1, name: "Away")) }
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: RenameIDPRequest.self).count == 1)
        #expect(await rig.run(upTo: 90) { await session.stopTempBasal() } == .accepted)
        await rig.run(for: 90, step: 1)
        _ = await rig.value(of: rename)
        #expect(rig.pump.tempRatesStopped == 1)
    }

    /// The upload's daily read of everything goes behind the pump's alarms, which a Mobi shows on the phone alone.
    @Test func theUploadsReadLetsAnAlarmGoFirst() async {
        let rig = await heldRig {
            $0.profiles[0].segments = (0..<12).map { .init(startMinute: $0 * 60) }
            $0.answers[MessageKey(IDPSegmentRequest.self)] = .late(seconds: 1)
        }
        let session = rig.session
        // The active profile is read first, as on any connection.
        await rig.run(for: 40, step: 0.5)
        func segments() -> Int { rig.pump.arrivals(of: IDPSegmentRequest.self).count }
        let before = segments()
        let all = Task { await session.readAllSettings() }
        for _ in 0..<60 where segments() < before + 2 { await rig.run(for: 0.5, step: 0.5) }
        #expect(segments() == before + 2)
        let alarms = rig.pump.arrivals(of: AlarmStatusRequest.self).count
        await session.enqueue([AlarmStatusRequest()], priority: .alerts)
        await rig.run(for: 3)
        #expect(rig.pump.arrivals(of: AlarmStatusRequest.self).count == alarms + 1)
        #expect(segments() < before + 8)
        await rig.run(for: 40, step: 0.5)
        #expect(await rig.value(of: all) == true)
        #expect(await profiles(rig).count == 2)
        let state = await session.state
        #expect(state.reminders != nil && state.cgmOutOfRangeAlert != nil)
    }

    /// Nobody waits for it, so a pump that leaves one of its reads unanswered is asked no more, and holds what is queued
    /// behind it for seconds, not a minute each.
    @Test func theUploadsReadGivesUpAtTheFirstSilence() async {
        let rig = await heldRig { $0.answers[MessageKey(SnoozeSettingsRequest.self)] = .silent }
        await rig.run(for: 40, step: 0.5)
        let session = rig.session, started = rig.clock.elapsed
        #expect(await rig.run(upTo: 60) { await session.readAllSettings() } == false)
        #expect(rig.clock.elapsed - started < 20)
        #expect(rig.pump.arrivals(of: SnoozeSettingsRequest.self).count == 1)
        #expect(await session.state.personalProfiles == nil)
    }

    @Test func theUploadsReadStopsForABolusAndAsksATslimNothing() async {
        let rig = await heldRig()
        await rig.session.setPreparingDose(1)
        let session = rig.session
        #expect(await rig.run(upTo: 60) { await session.readAllSettings() } == false)
        #expect(rig.pump.arrivals(of: RemindersRequest.self).isEmpty)
        let tslim = await heldRig(.tslim), other = tslim.session
        #expect(await tslim.run(upTo: 60) { await other.readAllSettings() } == false)
        #expect(tslim.pump.arrivals(of: RemindersRequest.self).isEmpty)
    }
}
