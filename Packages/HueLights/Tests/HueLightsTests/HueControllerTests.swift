import Foundation
import Synchronization
import Testing
import faBolusCore

@testable import HueLights

/// A bridge in memory: it records every command and applies it to its lights.
final class FakeBridge: HueBridgeAPI, Sendable {
    struct Sent: Equatable {
        var command: HueCommand
        var resource: HueResourceRef
    }

    let state:
        Mutex<(inventory: HueInventory, sent: [Sent], failing: HueFailure?, inventoryCalls: Int, missing: Set<String>)>

    init(_ inventory: HueInventory) { state = Mutex((inventory, [], nil, 0, [])) }

    var sent: [Sent] { state.withLock { $0.sent } }
    func fail(_ failure: HueFailure?) { state.withLock { $0.failing = failure } }
    var inventoryCalls: Int { state.withLock { $0.inventoryCalls } }

    func inventory() async throws(HueFailure) -> HueInventory {
        let result: Result<HueInventory, HueFailure> = state.withLock { s in
            s.inventoryCalls += 1
            if let failure = s.failing { return .failure(failure) }
            return .success(s.inventory)
        }
        return try result.get()
    }

    func send(_ command: HueCommand, to resource: HueResourceRef) async throws(HueFailure) {
        let failure: HueFailure? = state.withLock { s in
            if let failure = s.failing { return failure }
            if s.missing.contains(resource.id) { return .targetMissing("A light, room or zone") }
            s.sent.append(Sent(command: command, resource: resource))
            let lights: [String]
            switch resource.kind {
            case .light: lights = [resource.id]
            case .groupedLight:
                let groups = s.inventory.rooms + s.inventory.zones
                lights = groups.first { $0.groupedLightID == resource.id }?.lightIDs ?? []
            }
            for id in lights { Self.apply(command, to: id, in: &s.inventory) }
            return nil
        }
        if let failure { throw failure }
    }

    /// Someone at the switch.
    func setOn(_ on: Bool, _ ids: String...) {
        state.withLock { s in
            for id in ids { Self.apply(HueCommand(on: on), to: id, in: &s.inventory) }
        }
    }

    private static func apply(_ command: HueCommand, to id: String, in inventory: inout HueInventory) {
        guard let index = inventory.lights.firstIndex(where: { $0.id == id }) else { return }
        var snapshot = inventory.lights[index].snapshot
        snapshot.on = command.on
        if let brightness = command.brightness { snapshot.brightness = brightness }
        if let xy = command.xy { (snapshot.xy, snapshot.mirek) = (xy, nil) }
        if let mirek = command.mirek { (snapshot.xy, snapshot.mirek) = (nil, mirek) }
        inventory.lights[index].snapshot = snapshot
    }
}

final class MemoryStore: HueStatePersisting, Sendable {
    let value = Mutex<HueControllerState?>(nil)
    func loadState() -> HueControllerState? { value.withLock { $0 } }
    func saveState(_ state: HueControllerState) { value.withLock { $0 = state } }
}

final class TestClock: Sendable {
    let time = Mutex(now)
    let waits = Mutex<[Double]>([])
    var date: Date { time.withLock { $0 } }
    func advance(_ seconds: Double) { time.withLock { $0 = $0.addingTimeInterval(seconds) } }
    /// Waiting moves the clock, so pacing is seen without real time passing.
    func wait(_ seconds: Double) {
        waits.withLock { $0.append(seconds) }
        advance(seconds)
    }
}

let lamp = HueLightInfo(
    id: "L1", name: "Lamp", snapshot: HueLightSnapshot(on: true, brightness: 42, mirek: 366), supportsDimming: true,
    supportsColor: true, supportsTemperature: true)
let ceiling = HueLightInfo(
    id: "L2", name: "Ceiling", snapshot: HueLightSnapshot(on: false, brightness: 80, xy: CIEPoint(x: 0.2, y: 0.3)),
    supportsDimming: true, supportsColor: true, supportsTemperature: true)
let bedroom = HueGroupInfo(id: "room-1", name: "Bedroom", groupedLightID: "G1", lightIDs: ["L1", "L2"])
let inventory = HueInventory(lights: [lamp, ceiling], rooms: [bedroom], zones: [])
let bridge = HueBridgeConfig(
    host: "192.168.1.2", bridgeID: "001788fffe000000", name: "Hue", certificateSHA256: Data([1]))
let lampTarget = HueTarget(kind: .light, resourceID: "L1", name: "Lamp")

struct Rig {
    let fake = FakeBridge(inventory)
    let store = MemoryStore()
    let clock = TestClock()

    func controller() -> HueController {
        let fake = self.fake, clock = self.clock
        return HueController(
            store: store, makeClient: { _, _ in fake }, clock: { clock.date }, wait: { clock.wait($0) })
    }
}

func glucose(_ mgdl: Int, at date: Date) -> HueConditions {
    HueConditions(
        status: PhoneStatus(
            glucose: Observed(PumpGlucose(mgdl: mgdl, trend: nil), measuredAt: date, receivedAt: date),
            freshness: .standard, conditions: [], now: date),
        focusAsksForNight: false)
}

@Suite struct HueControllerTests {
    @Test func takingSavesEachLightThenSetsTheRoom() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        #expect(
            rig.fake.sent == [
                .init(
                    command: HueCommand.forLook(.lit(.green, brightness: 70))!,
                    resource: .init(kind: .groupedLight, id: "G1"))
            ])
        let held = await c.heldState
        #expect(held.saved == ["L1": lamp.snapshot, "L2": ceiling.snapshot])
        #expect(rig.store.loadState() == held)
        if case .ok = await c.currentStatus.link {} else { Issue.record("expected ok") }
    }

    @Test func anUnchangedLookIsNotSentAgain() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        for minute in 0..<5 {
            await c.setConditions(glucose(120 + minute, at: rig.clock.date))
            await c.settled()
            rig.clock.advance(60)
        }
        #expect(rig.fake.sent.count == 1)
        // Read once to take the room, then once a minute to see whether someone switched it off.
        #expect(rig.fake.inventoryCalls == 5)
        await c.setConditions(glucose(260, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.last?.command == HueCommand.forLook(.lit(.orange, brightness: 70)))
    }

    @Test func lettingGoRestoresEachLightAsItWas() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings { $0.dayMode = .alerts })
        let alert = HueConditions(
            status: PhoneStatus(
                glucose: nil, freshness: .standard, conditions: [pumpAlert(.cgmAlert, 1)], now: rig.clock.date),
            focusAsksForNight: false)
        await c.setConditions(alert)
        await c.settled()
        var cleared = alert
        cleared.status.conditions = []
        await c.setConditions(cleared)
        await c.settled()
        let restores = rig.fake.sent.dropFirst()
        // The lamp was on in a white; the ceiling was off and is only switched off again.
        #expect(
            Array(restores) == [
                .init(
                    command: HueCommand(on: true, brightness: 42, mirek: 366), resource: .init(kind: .light, id: "L1")),
                .init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L2"))
            ])
        #expect(await c.heldState == HueControllerState())
    }

    @Test func aRelaunchStillRestores() async {
        let rig = Rig()
        let first = rig.controller()
        await first.setBridge(bridge, key: "k")
        await first.setSettings(settings())
        await first.setConditions(glucose(120, at: rig.clock.date))
        await first.settled()
        // A new process with the saved state: the user turned the lights off meanwhile.
        let second = rig.controller()
        await second.setBridge(bridge, key: "k")
        await second.setSettings(settings { $0.enabled = false })
        await second.setConditions(glucose(120, at: rig.clock.date))
        await second.settled()
        #expect(rig.fake.sent.count == 3)
        #expect(rig.fake.sent.last?.command == HueCommand(on: false))
        #expect(rig.store.loadState() == HueControllerState())
    }

    @Test func aFailureIsReportedAndRetriedAfterAWait() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        rig.fake.fail(.unreachable)
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        guard case .failed(.unreachable, _) = await c.currentStatus.link else {
            Issue.record("expected unreachable")
            return
        }
        rig.fake.fail(nil)
        // Before the wait is over, nothing is tried.
        rig.clock.advance(10)
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.isEmpty)
        rig.clock.advance(30)
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.count == 1)
        if case .ok = await c.currentStatus.link {} else { Issue.record("expected ok") }
    }

    @Test func aFailedCommandIsSentAgain() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        rig.fake.fail(.rateLimited)
        await c.setConditions(glucose(300, at: rig.clock.date))
        await c.settled()
        rig.fake.fail(nil)
        rig.clock.advance(31)
        await c.setConditions(glucose(300, at: rig.clock.date))
        await c.settled()
        #expect(
            rig.fake.sent.map(\.command) == [
                HueCommand.forLook(.lit(.green, brightness: 70)), HueCommand.forLook(.lit(.orange, brightness: 70))
            ])
    }

    @Test func aChangedSettingIsTriedWithoutTheWait() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        rig.fake.fail(.unreachable)
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        rig.fake.fail(nil)
        await c.setSettings(settings { $0.inRangeWhite = true })
        await c.settled()
        #expect(rig.fake.sent.map(\.command) == [HueCommand.forLook(.lit(.white, brightness: 70))])
    }

    @Test func aLightStillHeldByAnotherTargetIsNotRestored() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings { $0.targets = [room, lampTarget] })
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        // Dropping the room: the ceiling goes back; the lamp is still the user's chosen light.
        await c.setSettings(settings { $0.targets = [lampTarget] })
        await c.settled()
        let after = rig.fake.sent.dropFirst(2)
        #expect(Array(after) == [.init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L2"))])
        #expect(await c.heldState.saved.keys.sorted() == ["L1"])
    }

    @Test func commandsArePacedUnderTheBridgeLimits() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        await c.setConditions(glucose(300, at: rig.clock.date))
        await c.settled()
        // The second grouped-light command waited out the one-second spacing.
        #expect(rig.clock.waits.withLock { $0 } == [HueController.groupSpacing])
    }

    @Test func aMissingTargetIsReported() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings { $0.targets = [HueTarget(kind: .zone, resourceID: "gone", name: "Hallway")] })
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        guard case .failed(.targetMissing("Hallway"), _) = await c.currentStatus.link else {
            Issue.record("expected the missing target")
            return
        }
        #expect(rig.fake.sent.isEmpty)
    }

    @Test func aMissingTargetDoesNotDarkenTheOthers() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        let gone = HueTarget(kind: .zone, resourceID: "gone", name: "Hallway")
        await c.setSettings(settings { $0.targets = [gone, lampTarget] })
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.map(\.resource) == [.init(kind: .light, id: "L1")])
        guard case .failed(.targetMissing("Hallway"), _) = await c.currentStatus.link else {
            Issue.record("expected the missing target")
            return
        }
    }

    @Test func aNewLookIsTriedWithoutWaitingOutAFailure() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        rig.fake.fail(.unreachable)
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        rig.fake.fail(nil)
        // Ten seconds on, well inside the wait: the same look waits, a new one (a low) goes at once.
        rig.clock.advance(10)
        await c.setConditions(glucose(121, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.isEmpty)
        await c.setConditions(glucose(60, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.map(\.command) == [HueCommand.forLook(.lit(.red, brightness: 70))])
    }

    @Test func forgettingTheBridgeDropsWhatWasHeld() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        #expect(await c.releaseAll())
        await c.setBridge(nil, key: nil)
        await c.settled()
        #expect(await c.currentStatus.link == .notPaired)
        #expect(rig.store.loadState() == HueControllerState())
    }

    @Test func aLightGoneFromTheBridgeDoesNotHoldUpTheRest() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        // The lamp was removed from the bridge: its restore is refused, the ceiling's still goes out.
        rig.fake.state.withLock { $0.missing = ["L1"] }
        await c.setSettings(settings { $0.enabled = false })
        await c.settled()
        #expect(rig.fake.sent.last == .init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L2")))
        #expect(await c.heldState == HueControllerState())
        if case .ok = await c.currentStatus.link {} else { Issue.record("expected ok") }
    }

    @Test func withoutABridgeNothingIsSent() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setSettings(settings())
        await c.setConditions(glucose(120, at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.inventoryCalls == 0)
        #expect(await c.currentStatus.look == .lit(.green, brightness: 70))
    }
}
