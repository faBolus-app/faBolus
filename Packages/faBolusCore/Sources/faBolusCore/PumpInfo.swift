import Foundation

/// The pump's identity and software as its version read reports them (PumpVersion, op 85). Display only: the
/// serial the pairing trusts comes from the handshake's own read, never from this.
public struct PumpVersionInfo: Sendable, Hashable {
    public var serialNumber: UInt32
    public var partNumber: UInt32
    /// The ARM and MSP software versions, as the pump numbers them (which processor each names on a Mobi
    /// isn't on record).
    public var armSoftwareVersion: UInt32
    public var mspSoftwareVersion: UInt32
    /// The model number the pump reports: 1004000 for every Mobi on record.
    public var modelNumber: UInt32

    public init(
        serialNumber: UInt32, partNumber: UInt32, armSoftwareVersion: UInt32, mspSoftwareVersion: UInt32,
        modelNumber: UInt32
    ) {
        self.serialNumber = serialNumber
        self.partNumber = partNumber
        self.armSoftwareVersion = armSoftwareVersion
        self.mspSoftwareVersion = mspSoftwareVersion
        self.modelNumber = modelNumber
    }
}

/// Each processor's software version as the pump's per-processor read reports it (op 142), on a pump whose read
/// plan sends it. Display only. A processor whose read didn't come back whole is nil.
public struct PumpSoftwareVersions: Sendable, Hashable, Codable {
    public var arm: String?
    public var ble: String?
    public var msp: String?

    /// The processor types asked for, in order: ARM 0, BLE 1, MSP 2 (not each confirmed on a Mobi).
    public static let mcuTypes = [0, 1, 2]

    public init(arm: String? = nil, ble: String? = nil, msp: String? = nil) {
        self.arm = arm
        self.ble = ble
        self.msp = msp
    }

    /// Takes `version` for the processor a reply names; false, and nothing taken, for a type not asked for.
    @discardableResult
    public mutating func set(_ version: String, mcuType: Int) -> Bool {
        switch mcuType {
        case 0: arm = version
        case 1: ble = version
        case 2: msp = version
        default: return false
        }
        return true
    }
}

/// The pump information screen's words.
public enum PumpInfoCopy {
    public static let title = "Pump information"
    public static let serialNumber = "Serial number"
    public static let partNumber = "Part number"
    public static let modelNumber = "Model number"
    public static let armSoftware = "Software (ARM)"
    public static let mspSoftware = "Software (MSP)"
    public static let footer = "As the pump last reported them. Read again each time this screen opens."
    public static let notRead = "The pump didn't answer. Its details show once it's connected."
    public static let notReadAgain = "The pump didn't answer just now. These are as it last reported them."
    public static let reading = "Reading the pump…"
    public static let processorSoftware = "Processor software"
    public static let armProcessor = "ARM"
    public static let bleProcessor = "Bluetooth (BLE)"
    public static let mspProcessor = "MSP"
    public static let processorFooter = "As the pump reported them when it last connected."

    /// A number the pump reports, as it reports it. Zero is a field the pump left empty.
    public static func number(_ value: UInt32) -> String { value == 0 ? "—" : String(value) }

    /// A processor's version as the pump reports it; none read shows a dash.
    public static func version(_ value: String?) -> String { value ?? "—" }
}

/// Where the paired pump's own user guide is published by its maker. Linked, never copied: faBolus shows none of
/// its content.
public enum PumpUserGuide {
    /// The page for the Mobi's user guide, on Tandem's support site. Whether it stays there isn't known
    /// (docs/ASSUMPTIONS.md).
    public static let mobiAddress = "https://support.tandemdiabetes.com/hc/en-us/articles/1500011388262-User-Guides"

    public static let linkTitle = "Mobi user guide (Tandem)"
    public static let footer = "Opens Tandem's own page in Safari. faBolus doesn't copy or change the guide."

    /// The guide for a model faBolus links one for: a Mobi, whose settings live only in the phone. A t:slim has
    /// its own screen and gets none here.
    public static func url(for model: PumpModel) -> URL? {
        switch model {
        case .mobi: return URL(string: mobiAddress)
        case .tslimX2, .unknown: return nil
        }
    }
}
