import Foundation
import Testing

@testable import HueLights

@Suite struct ClipV2DecodingTests {
    static let lights = #"""
        {"errors":[],"data":[
          {"id":"L1","type":"light","owner":{"rid":"D1","rtype":"device"},"metadata":{"name":"old name"},
           "on":{"on":true},"dimming":{"brightness":42.5,"min_dim_level":0.2},
           "color_temperature":{"mirek":366,"mirek_valid":true},
           "color":{"xy":{"x":0.45,"y":0.41},"gamut_type":"C"}},
          {"id":"L2","type":"light","owner":{"rid":"D2","rtype":"device"},
           "on":{"on":false},"dimming":{"brightness":80},
           "color_temperature":{"mirek":null,"mirek_valid":false},
           "color":{"xy":{"x":0.2,"y":0.3}}},
          {"id":"L3","type":"light","owner":{"rid":"D3","rtype":"device"},"on":{"on":true},
           "dimming":{"brightness":100}}
        ]}
        """#
    static let rooms = #"""
        {"errors":[],"data":[{"id":"R1","metadata":{"name":"Bedroom"},
          "children":[{"rid":"D1","rtype":"device"},{"rid":"D2","rtype":"device"}],
          "services":[{"rid":"G1","rtype":"grouped_light"}]}]}
        """#
    static let zones = #"""
        {"errors":[],"data":[{"id":"Z1","metadata":{"name":"Bedside"},
          "children":[{"rid":"L2","rtype":"light"},{"rid":"L9","rtype":"light"}],
          "services":[{"rid":"G2","rtype":"grouped_light"}]}]}
        """#
    static let devices = #"""
        {"errors":[],"data":[
          {"id":"D1","metadata":{"name":"Lamp"},"services":[{"rid":"L1","rtype":"light"},{"rid":"Z","rtype":"zigbee_connectivity"}]},
          {"id":"D2","metadata":{"name":"Ceiling"},"services":[{"rid":"L2","rtype":"light"}]},
          {"id":"D3","metadata":{"name":"Hall"},"services":[{"rid":"L3","rtype":"light"}]}
        ]}
        """#

    static func inventory() throws -> HueInventory {
        ClipV2.inventory(
            lights: try ClipV2.decode(ClipV2.Light.self, from: Data(lights.utf8)),
            rooms: try ClipV2.decode(ClipV2.Group.self, from: Data(rooms.utf8)),
            zones: try ClipV2.decode(ClipV2.Group.self, from: Data(zones.utf8)),
            devices: try ClipV2.decode(ClipV2.Device.self, from: Data(devices.utf8)))
    }

    @Test func lightsTakeTheirDeviceName() throws {
        let inv = try Self.inventory()
        #expect(inv.light("L1")?.name == "Lamp")
        #expect(inv.light("L3")?.supportsColor == false)
        #expect(inv.light("L3")?.supportsTemperature == false)
    }

    @Test func snapshotsKeepTheColorMode() throws {
        let inv = try Self.inventory()
        // Showing a white by temperature: restored as that temperature, not as xy.
        #expect(inv.light("L1")?.snapshot == HueLightSnapshot(on: true, brightness: 42.5, mirek: 366))
        #expect(inv.light("L2")?.snapshot == HueLightSnapshot(on: false, brightness: 80, xy: CIEPoint(x: 0.2, y: 0.3)))
    }

    @Test func roomsResolveThroughDevicesAndZonesThroughLights() throws {
        let inv = try Self.inventory()
        let room = try #require(inv.resolve(HueTarget(kind: .room, resourceID: "R1", name: "Bedroom")))
        #expect(room.lights == ["L1", "L2"])
        #expect(room.ref == HueResourceRef(kind: .groupedLight, id: "G1"))
        // A zone child the bridge has no light for is skipped.
        let zone = try #require(inv.resolve(HueTarget(kind: .zone, resourceID: "Z1", name: "Bedside")))
        #expect(zone.lights == ["L2"])
        let light = try #require(inv.resolve(HueTarget(kind: .light, resourceID: "L3", name: "Hall")))
        #expect(light.ref == HueResourceRef(kind: .light, id: "L3"))
        #expect(inv.resolve(HueTarget(kind: .room, resourceID: "gone", name: "x")) == nil)
    }

    @Test func targetsListRoomsZonesThenLights() throws {
        #expect(try Self.inventory().targets.map(\.name) == ["Bedroom", "Bedside", "Ceiling", "Hall", "Lamp"])
    }

    @Test func bridgeErrorsAreReported() {
        let body = Data(#"{"errors":[{"description":"invalid value"}],"data":[]}"#.utf8)
        #expect(throws: HueFailure.bridge("invalid value")) { try ClipV2.decode(ClipV2.Ref.self, from: body) }
    }
}

@Suite struct CommandTests {
    func json(_ command: HueCommand) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: command.body) as? [String: Any])
    }

    @Test func litColorIsXYWithBrightness() throws {
        let command = try #require(HueCommand.forLook(.lit(.red, brightness: 0)))
        let body = try json(command)
        #expect((body["on"] as? [String: Bool])?["on"] == true)
        #expect((body["dimming"] as? [String: Double])?["brightness"] == 0)
        #expect(body["color"] != nil && body["color_temperature"] == nil)
    }

    @Test func whiteIsATemperature() throws {
        let body = try json(try #require(HueCommand.forLook(.lit(.white, brightness: 10))))
        #expect((body["color_temperature"] as? [String: Int])?["mirek"] == 300)
        #expect(body["color"] == nil)
    }

    @Test func offSendsOnlyOff() throws {
        let body = try json(try #require(HueCommand.forLook(.off)))
        #expect(body.keys.sorted() == ["on"])
        #expect(HueCommand.forLook(.release) == nil)
    }

    @Test func aWhiteOnlyLightGetsOnlyBrightness() throws {
        let inv = try ClipV2DecodingTests.inventory()
        let command = try #require(HueCommand.forLook(.lit(.red, brightness: 5), light: inv.light("L3")))
        #expect(command == HueCommand(on: true, brightness: 5))
    }

    @Test func restoringAnOffLightOnlySwitchesItOff() {
        #expect(
            HueLightSnapshot(on: false, brightness: 50, xy: CIEPoint(x: 0.1, y: 0.2)).restoreCommand
                == HueCommand(on: false))
        #expect(
            HueLightSnapshot(on: true, brightness: 50, xy: CIEPoint(x: 0.1, y: 0.2)).restoreCommand
                == HueCommand(on: true, brightness: 50, xy: CIEPoint(x: 0.1, y: 0.2)))
    }
}

@Suite struct PairingReplyTests {
    @Test func success() throws {
        let body = Data(#"[{"success":{"username":"abc123","clientkey":"XYZ"}}]"#.utf8)
        #expect(try HuePairing.parsePairingReply(body) == "abc123")
    }

    @Test func linkButtonNotPressed() throws {
        let body = Data(#"[{"error":{"type":101,"address":"","description":"link button not pressed"}}]"#.utf8)
        #expect(try HuePairing.parsePairingReply(body) == nil)
    }

    @Test func otherErrorsFail() {
        let body = Data(#"[{"error":{"type":7,"description":"invalid value"}}]"#.utf8)
        #expect(throws: HueFailure.bridge("invalid value")) { try HuePairing.parsePairingReply(body) }
        #expect(throws: HueFailure.self) { try HuePairing.parsePairingReply(Data("nope".utf8)) }
    }
}
