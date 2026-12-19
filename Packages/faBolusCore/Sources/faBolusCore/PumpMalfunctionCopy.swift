import Foundation

/// What the app says about a pump malfunction on a pump that has no screen to say it: Tandem's malfunction
/// table (each bit of the malfunction status names the part that failed), the code Tandem's support asks
/// for, and the number to call. A pump with its own screen shows its malfunction there, and keeps the
/// generic text.
public enum PumpMalfunctionCopy {
    /// Tandem's names for the malfunction bits, as Tandem's Mobi app has them (the same table as jwoglom's
    /// MIT-licensed TandemKit).
    public static let names: [Int: String] = [
        0: "Software", 1: "CPU Core", 2: "ARM MSP", 3: "Sensor", 4: "Lipo", 5: "Touchscreen", 6: "NVM",
        7: "Display", 8: "MSP", 9: "Motor", 10: "External Binaries", 11: "Software init", 12: "Vibe",
        13: "Peripheral Power", 14: "P2", 15: "Datalog", 16: "Speaker", 17: "MSP Supply", 18: "CalData",
        19: "BTLE", 20: "AP", 21: "RTC", 22: "ARM BLE", 23: "Overtravel Stall", 24: "Undertravel Stall",
        25: "Pushoff Stall", 26: "Hardware crypto failure"
    ]

    /// Tandem Diabetes Care's technical support line in the US.
    public static let supportPhone = "1-877-801-6901"

    /// The code pairs the pump reports with no malfunction behind them (an empty reply and three codes
    /// jwoglom's driver found raised beside ordinary notifications).
    public static let ignorableCodes: Set<[Int]> = [[0, 0], [3, 0x2026], [18, 0x2077], [26, 0x2082]]

    public static let title = "Pump malfunction"

    /// The full-screen message a malfunction brings up on a pump with no screen, as Tandem's Mobi app words
    /// its banner: the headline and the line under it.
    public static let screenTitle = "Pump Malfunction"
    public static let screenSubtitle = "The pump cannot operate."

    /// What the watch's card says in place of `detail`, which doesn't fit above its button: what to do, with
    /// the number. The phone shows the whole text.
    public static let watchDetail = "Pump stopped. Call Tandem: \(supportPhone)"

    /// The support line as a link the phone can call.
    public static let supportPhoneURL = URL(string: "tel:18778016901")

    /// Tandem's code for it, "id-0xfault" (lowercase hex), as Tandem's Mobi app shows it.
    /// The button that sends the acknowledgement again from the Alerts tab.
    public static let acknowledgeButton = "Acknowledge"

    /// How the acknowledgement to the pump went, for the malfunction's Alerts row.
    public static func acknowledgement(_ outcome: DismissOutcome) -> String {
        switch outcome {
        case .cleared: return "Acknowledged on the pump."
        case .notCleared: return "The pump still lists it as not acknowledged."
        case .refused: return "The pump refused the acknowledgement."
        case .unconfirmed: return "The pump didn't answer the acknowledgement."
        case .unsupported: return "faBolus couldn't send the acknowledgement for this malfunction."
        }
    }

    public static func code(id: Int, fault: Int) -> String { "\(id)-0x\(String(fault, radix: 16))" }

    /// The text for malfunction `bit`. Its code isn't in it: the app shows the code beside it
    /// (`PumpAlert.faultCode`), and a notification's text stays the same when the code arrives.
    public static func detail(bit: Int) -> String {
        let part = names[bit].map { "\($0) malfunction" } ?? "Malfunction \(bit)"
        return "The pump has stopped and can't deliver insulin or show CGM readings (\(part)). Call Tandem Diabetes "
            + "Care Technical Support at \(supportPhone), and use your backup plan for insulin."
    }
}
