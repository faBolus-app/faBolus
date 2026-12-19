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
    public static let reading = "Reading the pump…"

    /// A number the pump reports, as it reports it. Zero is a field the pump left empty.
    public static func number(_ value: UInt32) -> String { value == 0 ? "—" : String(value) }
}

/// Where the paired pump's own user guide is published by its maker. Linked, never copied: faBolus shows none of
/// its content.
public enum PumpUserGuide {
    /// Tandem's page for the Mobi's user guide: the address Tandem's Mobi app's Help screen opens for it, on Tandem's
    /// support site. Whether it stays there isn't known (docs/UNVERIFIED-GUESSES.md).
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
