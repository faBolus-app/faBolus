import Foundation

/// The pairing step a Mobi advertises in its manufacturer data's last byte: 0x11 while it sits on its
/// charging pad, 0x12 once it is ready for its code after its button is pressed twice. Both values are on
/// record from real Mobis (jwoglom's driver steers its pairing screens by them). A t:slim advertises none.
public enum PumpPairingStep: UInt8, Sendable, Hashable, Codable {
    case onChargingPad = 0x11
    case readyForCode = 0x12

    /// The step in CoreBluetooth's manufacturer data, or `nil` when the last byte names none.
    public init?(manufacturerData data: [UInt8]?) {
        guard let last = data?.last else { return nil }
        self.init(rawValue: last)
    }
}

/// The steps of pairing a pump with no screen, as Tandem's Mobi app walks through them: the pump on its
/// charging pad, then picked up and its button pressed twice, then the code. Which step shows comes from the
/// step the pump advertises, when the link passes it on; without it every step is shown in order.
public enum MobiPairingPhase: Sendable, Hashable, CaseIterable {
    case placeOnChargingPad
    case pressButtonTwice
    case enterCode

    /// The phase the pumps heard put the user in: any pump ready for its code, else any on its pad, else the
    /// first step. `nil` while no pump has advertised a step, so the screen shows all three.
    public static func current(steps: [PumpPairingStep?]) -> MobiPairingPhase? {
        let known = steps.compactMap { $0 }
        if known.contains(.readyForCode) { return .enterCode }
        if known.contains(.onChargingPad) { return .pressButtonTwice }
        return known.isEmpty ? nil : .placeOnChargingPad
    }
}
