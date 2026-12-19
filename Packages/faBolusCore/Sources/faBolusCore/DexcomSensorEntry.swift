import Foundation

/// What the user types to manage a Dexcom sensor on a pump with no screen of its own, checked as Tandem's
/// Mobi app checks it: a G6 transmitter ID, a G6 sensor code and a G7 pairing code.
public enum DexcomSensorEntry {
    /// The characters a G6 transmitter ID may hold: no I, O, V or Z.
    static let transmitterCharacters = Set("ABCDEFGHJKLMNPQRSTUWXY0123456789")

    /// The ID a pump reports when no transmitter is set.
    public static let unsetTransmitterID = "000001"

    /// Whether `text`, upper-cased, can still become a transmitter ID: at most 6 characters, each allowed,
    /// starting with 8. Tandem's app refuses any other key press.
    public static func acceptsTransmitterIDInput(_ text: String) -> Bool {
        let id = text.uppercased()
        return id.count <= 6 && id.allSatisfy(transmitterCharacters.contains) && (id.first.map { $0 == "8" } ?? true)
    }

    /// A complete transmitter ID: 6 allowed characters, starting with 8.
    public static func isTransmitterID(_ text: String) -> Bool {
        acceptsTransmitterIDInput(text) && text.count == 6
    }

    /// A transmitter is set on the pump: its ID isn't empty or the unset one. Tandem's app offers Start Sensor
    /// for a G6 only then.
    public static func transmitterIsSet(_ reported: String?) -> Bool {
        guard let id = reported?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return false }
        return id != unsetTransmitterID
    }

    /// The G6 sensor code to send: blank (skipped, or no code) is 0, as Tandem's app sends it; four digits are
    /// that number. Anything else is nil: Tandem's app goes on only with four digits or none.
    public static func sensorCode(_ text: String) -> Int? {
        if text.isEmpty { return 0 }
        guard text.count == 4, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber) else { return nil }
        return Int(text)
    }

    /// A G7 pairing code: four digits, not one of the codes Tandem's Mobi app refuses.
    public static func isG7PairingCode(_ text: String) -> Bool {
        text.count == 4 && text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber)
            && !invalidG7PairingCodes.contains(text)
    }

    /// The pairing codes refused because they read as a different code upside down, so a code on an applicator
    /// held the wrong way up can't be mistaken for another: four digits drawn only from 0, 6, 8 and 9 (the digits
    /// that read as digits when turned over: 6 and 9 swap) that aren't the same turned over. All 240 of them,
    /// which is the set Tandem's Mobi app refuses.
    public static let invalidG7PairingCodes: Set<String> = {
        let turned: [Character: Character] = ["0": "0", "6": "9", "8": "8", "9": "6"]
        let digits = Array(turned.keys)
        var codes = Set<String>()
        for a in digits {
            for b in digits {
                for c in digits {
                    for d in digits {
                        let code = [a, b, c, d]
                        let upsideDown = code.reversed().compactMap { turned[$0] }
                        if code != upsideDown { codes.insert(String(code)) }
                    }
                }
            }
        }
        return codes
    }()
}

/// The words for managing a Dexcom sensor from the phone: what Tandem's Mobi app says, in faBolus's own words.
public enum DexcomCopy {
    public static let transmitterTitle = "Transmitter ID"
    public static let transmitterVerify = "Transmitter ID again"
    public static let transmitterMismatch = "The two transmitter IDs are different. Type them again."
    public static let transmitterSaved = "The pump has the new transmitter ID."
    public static let transmitterNotSaved = "The pump didn't save the transmitter ID"

    public static let startTitle = "Start a G6 sensor"
    public static let sensorCodeInfo =
        "Type the sensor code if you have one.\n\nIf there's no code, or a Dexcom app already started this sensor, "
        + "tap “Skip”."
    public static let sensorCodeHint = "Sensor code"
    public static let sensorCodeInvalid = "That isn't a valid sensor code. Check it and type it again."
    public static let readyToStart =
        "The pump is ready to start the sensor. Its readings show on the dashboard once they come in."
    public static let started = "The sensor has started."
    public static let unableToStartTitle = "The sensor didn't start"
    public static let startRefused = "The pump answered that it didn't start the sensor."

    public static let stopTitle = "Stop the sensor"
    public static let stopConfirm =
        "Stopping ends this sensor's session, and it can't be started again.\n\nReadings already taken stay on the "
        + "dashboard.\n\nStop the sensor?"
    public static let stopConfirmAgain = "Stop it for good? A stopped sensor can't be restarted."
    public static let stopped = "The sensor has stopped."
    public static let notStopped = "The pump didn't stop the sensor."

    public static let g7Title = "Pair a G7 sensor"
    public static let g7Info = "Type the 4-digit pairing code printed on the applicator of the G7 sensor you put on."
    public static let g7Code = "Pairing code"
    public static let g7Verify = "Pairing code again"
    public static let g7Invalid = "That isn't a valid pairing code. Check it and type it again."
    public static let g7Pairing = "Connecting the pump to the sensor…"
    public static let g7Paired = "The pump is paired with the G7 sensor."
    public static let g7NotStartedTitle = "The sensor session didn't start"
    public static let g7NotStarted = "The sensor is on, but the pump couldn't connect to it."

    /// A write whose answer didn't come: it may or may not have been done.
    public static let unconfirmedTitle = "No answer yet"
    public static let unconfirmed =
        "The pump's answer didn't arrive, so it isn't known yet whether it did this. faBolus reads the pump's "
        + "sensor status next: wait for it before trying again."
    public static let notConnected =
        "The pump has to be connected to this phone for this. Keep the phone near the pump, with Bluetooth on."
    public static let notWhileBolus = "Not while a bolus is being delivered. Try again once it has finished."
    public static let statusNotRead = "The pump's sensor status hasn't been read recently. Wait for faBolus to read it."
    public static let notSent = "Nothing was sent to the pump."
    public static let sessionRunning = "Not while a sensor session is running. Stop it first."
}
