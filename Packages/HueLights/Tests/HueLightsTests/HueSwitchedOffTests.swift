import Foundation
import Testing
import faBolusCore

@testable import HueLights

private let lowAlert = pumpAlert(.cgmAlert, 1)
private let highAlert = pumpAlert(.cgmAlert, 2)
private let lowInsulin = pumpAlert(.alert, 0)

private func alerts(_ list: [AlertCondition], at date: Date) -> HueConditions {
    HueConditions(
        status: PhoneStatus(glucose: nil, freshness: .standard, conditions: list, now: date), focusAsksForNight: false)
}

private func nightAlerts(_ change: (inout HueSettings) -> Void = { _ in }) -> HueSettings {
    settings {
        $0.nightByManualSwitch = true
        $0.nightMode = .alerts
        change(&$0)
    }
}

/// Runs one pass at the rig's clock, then moves the clock past the read spacing.
private func pass(_ c: HueController, _ rig: Rig, _ conditions: (Date) -> HueConditions) async {
    await c.setConditions(conditions(rig.clock.date))
    await c.settled()
    rig.clock.advance(HueController.readSpacing)
}

@Suite struct HueNightTests {
    @Test func aLightThatIsOnIsLeftAloneAtNight() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(nightAlerts { $0.targets = [lampTarget] })
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.isEmpty)
        #expect(await c.heldState == HueControllerState())
        if case .ok = await c.currentStatus.link {} else { Issue.record("expected ok") }
        // Clearing the alert sends nothing either: there was nothing to put back.
        await pass(c, rig) { alerts([], at: $0) }
        #expect(rig.fake.sent.isEmpty)
    }

    @Test func aLightSwitchedOffAtNightIsTakenAtTheNextRead() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(nightAlerts { $0.targets = [lampTarget] })
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        rig.fake.setOn(false, "L1")
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.map(\.command) == [HueCommand.forLook(.lit(.red, brightness: 0), light: lamp)])
        // When the low clears the lamp goes back off, as it was when faBolus took it.
        await pass(c, rig) { alerts([], at: $0) }
        #expect(rig.fake.sent.last == .init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L1")))
    }

    @Test func aRoomWithAnyLightOnIsLeftAloneAtNight() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        // The lamp is on and the ceiling off.
        await c.setSettings(nightAlerts())
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.isEmpty)
        rig.fake.setOn(false, "L1")
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.map(\.resource) == [.init(kind: .groupedLight, id: "G1")])
    }

    @Test func aLightThatIsOnIsStillTakenInTheDay() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(
            settings {
                $0.targets = [lampTarget]
                $0.dayMode = .alerts
            })
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.count == 1)
    }

    @Test func lightsHeldFromTheDayGoOffWhenNightShowsNothing() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        // Taken in the evening with the lamp on, colored by glucose.
        await c.setSettings(settings())
        await pass(c, rig) { glucose(120, at: $0) }
        await c.setSettings(nightAlerts())
        await pass(c, rig) { glucose(120, at: $0) }
        #expect(
            Array(rig.fake.sent.dropFirst()) == [
                .init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L1")),
                .init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L2"))
            ])
        #expect(await c.heldState == HueControllerState())
    }

    @Test func anAlertThatOutlastsTheDayEndsWithTheLightsOff() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings { $0.dayMode = .alerts })
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        await c.setSettings(nightAlerts())
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        await pass(c, rig) { alerts([], at: $0) }
        #expect(rig.fake.sent.suffix(2).map(\.command) == [HueCommand(on: false), HueCommand(on: false)])
    }

    /// Turning faBolus's lights off, or unchoosing a light, at night: each light goes back as it was.
    @Test(arguments: [false, true]) func lettingGoByChoiceAtNightStillPutsThemBack(unchoose: Bool) async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await pass(c, rig) { glucose(120, at: $0) }
        let night = settings {
            $0.nightByManualSwitch = true
            $0.nightMode = .glucose
        }
        await c.setSettings(night)
        await pass(c, rig) { glucose(120, at: $0) }
        if unchoose {
            var without = night
            without.targets = [lampTarget]
            await c.setSettings(without)
            await c.settled()
        } else {
            #expect(await c.releaseAll())
        }
        #expect(
            Array(rig.fake.sent.suffix(2)) == [
                .init(
                    command: HueCommand(on: true, brightness: 42, mirek: 366), resource: .init(kind: .light, id: "L1")),
                .init(command: HueCommand(on: false), resource: .init(kind: .light, id: "L2"))
            ])
    }

    @Test func aLeftAloneLightIsNotReadOnEveryStatusChange() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(nightAlerts { $0.targets = [lampTarget] })
        for _ in 0..<5 {
            await c.setConditions(alerts([lowAlert], at: rig.clock.date))
            await c.settled()
            rig.clock.advance(5)
        }
        #expect(rig.fake.inventoryCalls == 1)
    }
}

@Suite struct HueSwitchedOffTests {
    private func dayAlerts() -> HueSettings { settings { $0.dayMode = .alerts } }

    @Test func aLightSwitchedOffDuringAnAlertStaysOffAndIsNotPutBack() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(dayAlerts())
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.count == 1)
        rig.fake.setOn(false, "L1", "L2")
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.count == 1)
        #expect(await c.heldState.held.isEmpty)
        #expect(await c.heldState.saved.isEmpty)
        #expect(await c.heldState.dismissed == [room.id: .alert(.lowGlucose)])
        // The low clears: the lamp was on before the alert, but someone switched it off since.
        await pass(c, rig) { alerts([], at: $0) }
        #expect(rig.fake.sent.count == 1)
        #expect(await c.heldState == HueControllerState())
        // The next alert lights it again.
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.count == 2)
    }

    @Test func aMoreUrgentAlertLightsASwitchedOffLightAgain() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(dayAlerts())
        await pass(c, rig) { alerts([highAlert], at: $0) }
        rig.fake.setOn(false, "L1", "L2")
        await pass(c, rig) { alerts([highAlert], at: $0) }
        await pass(c, rig) { alerts([highAlert, lowAlert], at: $0) }
        #expect(
            rig.fake.sent.map(\.command) == [
                HueCommand.forLook(.lit(.orange, brightness: 70)), HueCommand.forLook(.lit(.red, brightness: 70))
            ])
    }

    @Test func aCalmerAlertLeavesItOffButALaterRiseLightsIt() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(dayAlerts())
        await pass(c, rig) { alerts([lowAlert, lowInsulin], at: $0) }
        rig.fake.setOn(false, "L1", "L2")
        await pass(c, rig) { alerts([lowAlert, lowInsulin], at: $0) }
        // The low ends, low insulin is still showing: the light stays off.
        await pass(c, rig) { alerts([lowInsulin], at: $0) }
        #expect(rig.fake.sent.count == 1)
        #expect(await c.heldState.dismissed == [room.id: .alert(.pumpSupplies)])
        // A high an hour later is more urgent than low insulin.
        await pass(c, rig) { alerts([lowInsulin, highAlert], at: $0) }
        #expect(rig.fake.sent.last?.command == HueCommand.forLook(.lit(.orange, brightness: 70)))
    }

    @Test func aSwitchOffIsSeenBeforeACalmerLookIsSent() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(dayAlerts())
        await c.setConditions(alerts([lowAlert, lowInsulin], at: rig.clock.date))
        await c.settled()
        rig.fake.setOn(false, "L1", "L2")
        // Past the settle time but well inside the read spacing, the low clears and low insulin would show.
        rig.clock.advance(HueController.settleTime + 5)
        await c.setConditions(alerts([lowInsulin], at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.count == 1)
    }

    @Test func lightsReadOffJustAfterACommandAreNotTakenAsSwitchedOff() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(dayAlerts())
        await c.setConditions(alerts([lowAlert, lowInsulin], at: rig.clock.date))
        await c.settled()
        // The bridge still reports the grouped command's lights off two seconds on.
        rig.fake.setOn(false, "L1", "L2")
        rig.clock.advance(2)
        await c.setConditions(alerts([lowInsulin], at: rig.clock.date))
        await c.settled()
        #expect(rig.fake.sent.last?.command == HueCommand.forLook(.lit(.blue, brightness: 70)))
        #expect(await c.heldState.dismissed.isEmpty)
    }

    @Test func aSwitchOffSurvivesARelaunch() async {
        let rig = Rig()
        let first = rig.controller()
        await first.setBridge(bridge, key: "k")
        await first.setSettings(dayAlerts())
        await pass(first, rig) { alerts([lowAlert], at: $0) }
        rig.fake.setOn(false, "L1", "L2")
        await pass(first, rig) { alerts([lowAlert], at: $0) }
        // A new process, told its settings and bridge before the phone's first status, as the app does.
        let second = rig.controller()
        await second.setSettings(dayAlerts())
        await second.setBridge(bridge, key: "k")
        await second.settled()
        #expect(await second.heldState.dismissed == [room.id: .alert(.lowGlucose)])
        await pass(second, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.count == 1)
    }

    @Test func heldLightsAreNotLetGoBeforeTheFirstStatus() async {
        let rig = Rig()
        let first = rig.controller()
        await first.setBridge(bridge, key: "k")
        await first.setSettings(settings())
        await pass(first, rig) { glucose(120, at: $0) }
        let second = rig.controller()
        await second.setSettings(settings())
        await second.setBridge(bridge, key: "k")
        await second.settled()
        #expect(rig.fake.sent.count == 1)
        #expect(await second.heldState.held.keys.sorted() == [room.id])
    }

    @Test func aGlucoseLightSwitchedOffStaysOffUntilSwitchedOn() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await pass(c, rig) { glucose(120, at: $0) }
        rig.fake.setOn(false, "L1", "L2")
        await pass(c, rig) { glucose(120, at: $0) }
        // Another band, even a low, leaves it off.
        await pass(c, rig) { glucose(260, at: $0) }
        await pass(c, rig) { glucose(60, at: $0) }
        #expect(rig.fake.sent.count == 1)
        #expect(await c.heldState.dismissed == [room.id: .glucose])
        // Switched back on, it is colored again at the next read, and put back as it was then.
        rig.fake.setOn(true, "L1")
        await pass(c, rig) { glucose(60, at: $0) }
        #expect(rig.fake.sent.last?.command == HueCommand.forLook(.lit(.red, brightness: 70)))
        #expect(await c.heldState.saved["L1"]?.on == true)
        #expect(await c.heldState.saved["L2"]?.on == false)
    }

    @Test func aGlucoseLightSwitchedBackOnAtNightIsLeftAlone() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        rig.fake.setOn(false, "L1")
        await c.setSettings(
            settings {
                $0.nightByManualSwitch = true
                $0.nightMode = .glucose
            })
        await pass(c, rig) { glucose(120, at: $0) }
        #expect(rig.fake.sent.count == 1)
        rig.fake.setOn(false, "L1", "L2")
        await pass(c, rig) { glucose(120, at: $0) }
        rig.fake.setOn(true, "L1")
        await pass(c, rig) { glucose(120, at: $0) }
        #expect(rig.fake.sent.count == 1)
        #expect(await c.heldState.dismissed.isEmpty)
    }

    @Test func anAlertLightsALightSwitchedOffUnderTheGlucoseColor() async {
        let rig = Rig()
        let c = rig.controller()
        await c.setBridge(bridge, key: "k")
        await c.setSettings(settings())
        await pass(c, rig) { glucose(120, at: $0) }
        rig.fake.setOn(false, "L1", "L2")
        await pass(c, rig) { glucose(120, at: $0) }
        // Night comes with alerts only: nothing showing ends the wait; the low that follows lights it.
        rig.fake.setOn(false, "L1", "L2")
        await c.setSettings(
            settings {
                $0.nightByManualSwitch = true
                $0.nightMode = .alerts
            })
        await pass(c, rig) { alerts([], at: $0) }
        #expect(await c.heldState.dismissed.isEmpty)
        await pass(c, rig) { alerts([lowAlert], at: $0) }
        #expect(rig.fake.sent.last?.command == HueCommand.forLook(.lit(.red, brightness: 0)))
    }

    @Test func aStateSavedBeforeSwitchOffsStillDecodes() throws {
        var state = HueControllerState()
        state.saved = ["L1": lamp.snapshot]
        let data = try JSONEncoder().encode(state)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["dismissed"] = nil
        let old = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(HueControllerState.self, from: old) == state)
    }

    @Test func aSwitchedOffTargetIsRemembered() async throws {
        var state = HueControllerState()
        state.dismissed = [room.id: .alert(.highGlucose)]
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(HueControllerState.self, from: data) == state)
    }
}
