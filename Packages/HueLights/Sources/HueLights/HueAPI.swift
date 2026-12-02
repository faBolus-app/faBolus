import Foundation

/// A resource a command is sent to: one light, or the grouped light of a room or zone.
public struct HueResourceRef: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case light
        case groupedLight = "grouped_light"
    }

    public var kind: Kind
    public var id: String

    public init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }
}

/// One light as the bridge reports it: what it can do and what it is showing.
public struct HueLightInfo: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var snapshot: HueLightSnapshot
    public var supportsDimming: Bool
    public var supportsColor: Bool
    public var supportsTemperature: Bool

    public init(
        id: String, name: String, snapshot: HueLightSnapshot, supportsDimming: Bool, supportsColor: Bool,
        supportsTemperature: Bool
    ) {
        self.id = id
        self.name = name
        self.snapshot = snapshot
        self.supportsDimming = supportsDimming
        self.supportsColor = supportsColor
        self.supportsTemperature = supportsTemperature
    }
}

/// A room or zone: its lights, and the grouped light that sets them all in one command.
public struct HueGroupInfo: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var groupedLightID: String?
    public var lightIDs: [String]

    public init(id: String, name: String, groupedLightID: String?, lightIDs: [String]) {
        self.id = id
        self.name = name
        self.groupedLightID = groupedLightID
        self.lightIDs = lightIDs
    }
}

/// What a light was showing, kept so it can be put back when faBolus lets go of it.
public struct HueLightSnapshot: Sendable, Hashable, Codable {
    public var on: Bool
    public var brightness: Double?
    public var xy: CIEPoint?
    /// Set only when the light was showing a white by color temperature, so the restore picks the same mode.
    public var mirek: Int?

    public init(on: Bool, brightness: Double? = nil, xy: CIEPoint? = nil, mirek: Int? = nil) {
        self.on = on
        self.brightness = brightness
        self.xy = xy
        self.mirek = mirek
    }

    /// The command that puts it back. An off light is only switched off: a brightness or color sent to it
    /// would turn it on.
    public var restoreCommand: HueCommand {
        guard on else { return HueCommand(on: false) }
        if let mirek { return HueCommand(on: true, brightness: brightness, mirek: mirek) }
        return HueCommand(on: true, brightness: brightness, xy: xy)
    }
}

/// The bridge's lights, rooms and zones.
public struct HueInventory: Sendable, Hashable, Codable {
    public var lights: [HueLightInfo]
    public var rooms: [HueGroupInfo]
    public var zones: [HueGroupInfo]

    public init(lights: [HueLightInfo], rooms: [HueGroupInfo], zones: [HueGroupInfo]) {
        self.lights = lights
        self.rooms = rooms
        self.zones = zones
    }

    public func light(_ id: String) -> HueLightInfo? { lights.first { $0.id == id } }

    func group(for target: HueTarget) -> HueGroupInfo? {
        switch target.kind {
        case .light: nil
        case .room: rooms.first { $0.id == target.resourceID }
        case .zone: zones.first { $0.id == target.resourceID }
        }
    }

    /// The lights a target covers, and the resource a command for it goes to; `nil` when the bridge no
    /// longer has it.
    func resolve(_ target: HueTarget) -> (lights: [String], ref: HueResourceRef)? {
        switch target.kind {
        case .light:
            guard light(target.resourceID) != nil else { return nil }
            return ([target.resourceID], HueResourceRef(kind: .light, id: target.resourceID))
        case .room, .zone:
            guard let group = group(for: target), let grouped = group.groupedLightID else { return nil }
            return (group.lightIDs, HueResourceRef(kind: .groupedLight, id: grouped))
        }
    }

    /// Every target the user can pick: rooms, then zones, then single lights, each by name.
    public var targets: [HueTarget] {
        rooms.sorted { $0.name < $1.name }.map { HueTarget(kind: .room, resourceID: $0.id, name: $0.name) }
            + zones.sorted { $0.name < $1.name }.map { HueTarget(kind: .zone, resourceID: $0.id, name: $0.name) }
            + lights.sorted { $0.name < $1.name }.map { HueTarget(kind: .light, resourceID: $0.id, name: $0.name) }
    }
}

/// One state change for a light or grouped light. Fields left `nil` aren't sent.
public struct HueCommand: Sendable, Hashable, Codable {
    public var on: Bool
    public var brightness: Double?
    public var xy: CIEPoint?
    public var mirek: Int?

    public init(on: Bool, brightness: Double? = nil, xy: CIEPoint? = nil, mirek: Int? = nil) {
        self.on = on
        self.brightness = brightness
        self.xy = xy
        self.mirek = mirek
    }

    /// The command for a look; `nil` for `.release`, which restores each light instead. `light` limits it
    /// to what one light can do; a grouped light gets everything and each bulb takes what it can.
    static func forLook(_ look: HueLook, light: HueLightInfo? = nil) -> HueCommand? {
        switch look {
        case .release: return nil
        case .off: return HueCommand(on: false)
        case .lit(let color, let brightness):
            var command = HueCommand(on: true)
            if light?.supportsDimming ?? true { command.brightness = brightness }
            if let mirek = color.whiteMirek {
                if light?.supportsTemperature ?? true { command.mirek = mirek }
            } else if light?.supportsColor ?? true {
                command.xy = color.xy
            }
            return command
        }
    }

    /// The CLIP v2 body.
    public var body: Data {
        var json: [String: Any] = ["on": ["on": on]]
        if let brightness { json["dimming"] = ["brightness": brightness] }
        if let xy { json["color"] = ["xy": ["x": xy.x, "y": xy.y]] }
        if let mirek { json["color_temperature"] = ["mirek": mirek] }
        // A dictionary of plain JSON values always serializes.
        return (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data()
    }
}

/// Why a bridge call failed.
public enum HueFailure: Error, Sendable, Hashable {
    /// No answer: the bridge is off, on another network, or Local Network access is off.
    case unreachable
    /// The bridge no longer knows the app's key: pair again.
    case unauthorized
    /// The bridge's certificate isn't the one seen when it was paired.
    case certificateChanged
    /// The bridge asked for fewer commands.
    case rateLimited
    /// A light, room or zone the user picked is gone from the bridge.
    case targetMissing(String)
    /// The bridge answered with an error of its own.
    case bridge(String)

    public var message: String {
        switch self {
        case .unreachable:
            "Can't reach the bridge. Check it's on and on the same network, and that faBolus has Local Network access."
        case .unauthorized: "The bridge no longer accepts faBolus. Pair again."
        case .certificateChanged:
            "The bridge's certificate changed since it was paired. Pair again if this is your bridge."
        case .rateLimited: "The bridge asked for fewer commands. faBolus tries again shortly."
        case .targetMissing(let name): "\(name) is no longer on the bridge. Choose the lights again."
        case .bridge(let text): "The bridge said: \(text)"
        }
    }
}

/// The calls the controller makes. The app's is `HueHTTPClient`; tests pass a fake bridge.
public protocol HueBridgeAPI: Sendable {
    func inventory() async throws(HueFailure) -> HueInventory
    func send(_ command: HueCommand, to resource: HueResourceRef) async throws(HueFailure)
}

// MARK: - CLIP v2 decoding

/// CLIP v2's response envelope and the parts of each resource faBolus reads.
enum ClipV2 {
    struct Envelope<T: Decodable>: Decodable {
        var errors: [ErrorItem]?
        var data: [T]?
    }

    struct ErrorItem: Decodable { var description: String }

    struct Ref: Decodable {
        var rid: String
        var rtype: String
    }

    struct Metadata: Decodable { var name: String? }

    struct Light: Decodable {
        struct On: Decodable { var on: Bool }
        struct Dimming: Decodable { var brightness: Double? }
        struct XY: Decodable {
            var x: Double
            var y: Double
        }
        struct Color: Decodable { var xy: XY? }
        struct Temperature: Decodable {
            var mirek: Int?
            var mirekValid: Bool?
            enum CodingKeys: String, CodingKey {
                case mirek
                case mirekValid = "mirek_valid"
            }
        }

        var id: String
        var owner: Ref?
        var metadata: Metadata?
        var on: On?
        var dimming: Dimming?
        var color: Color?
        var colorTemperature: Temperature?

        enum CodingKeys: String, CodingKey {
            case id, owner, metadata, on, dimming, color
            case colorTemperature = "color_temperature"
        }
    }

    struct Group: Decodable {
        var id: String
        var metadata: Metadata?
        var children: [Ref]?
        var services: [Ref]?
    }

    struct Device: Decodable {
        var id: String
        var metadata: Metadata?
        var services: [Ref]?
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws(HueFailure) -> [T] {
        let envelope: Envelope<T>
        do {
            envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
        } catch {
            throw .bridge("an answer faBolus can't read")
        }
        if let first = envelope.errors?.first { throw .bridge(first.description) }
        return envelope.data ?? []
    }

    /// The inventory from the light, room, zone and device lists. A room's children are devices, each of
    /// which owns its light services; a zone's children are lights.
    static func inventory(lights: [Light], rooms: [Group], zones: [Group], devices: [Device]) -> HueInventory {
        let deviceNames = Dictionary(devices.map { ($0.id, $0.metadata?.name) }, uniquingKeysWith: { a, _ in a })
        let lightsByDevice = Dictionary(
            devices.map { ($0.id, ($0.services ?? []).filter { $0.rtype == "light" }.map(\.rid)) },
            uniquingKeysWith: { a, _ in a })
        let infos = lights.map { light -> HueLightInfo in
            let name = light.owner.flatMap { deviceNames[$0.rid] ?? nil } ?? light.metadata?.name ?? "Light"
            let mirek = light.colorTemperature?.mirekValid == true ? light.colorTemperature?.mirek : nil
            let xy = light.color?.xy.map { CIEPoint(x: $0.x, y: $0.y) }
            let snapshot = HueLightSnapshot(
                on: light.on?.on ?? false, brightness: light.dimming?.brightness, xy: mirek == nil ? xy : nil,
                mirek: mirek)
            return HueLightInfo(
                id: light.id, name: name, snapshot: snapshot, supportsDimming: light.dimming != nil,
                supportsColor: light.color != nil, supportsTemperature: light.colorTemperature != nil)
        }
        let known = Set(lights.map(\.id))
        func group(_ g: Group) -> HueGroupInfo {
            let children = g.children ?? []
            let ids = children.flatMap { child -> [String] in
                switch child.rtype {
                case "light": [child.rid]
                case "device": lightsByDevice[child.rid] ?? []
                default: []
                }
            }
            var seen = Set<String>()
            let unique = ids.filter { known.contains($0) && seen.insert($0).inserted }
            let grouped = (g.services ?? []).first { $0.rtype == "grouped_light" }?.rid
            return HueGroupInfo(id: g.id, name: g.metadata?.name ?? "Group", groupedLightID: grouped, lightIDs: unique)
        }
        return HueInventory(lights: infos, rooms: rooms.map(group), zones: zones.map(group))
    }
}
