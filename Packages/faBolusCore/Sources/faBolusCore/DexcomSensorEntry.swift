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

    /// The 240 pairing codes Tandem's Mobi app refuses (its `getInvalidPairingCodes`), each of the digits 0, 6,
    /// 8 and 9 only.
    public static let invalidG7PairingCodes: Set<String> = [
        "0006", "0008", "0009", "0060", "0066", "0068", "0069", "0080", "0086", "0088", "0089", "0090",
        "0096", "0098", "0099", "0600", "0606", "0608", "0609", "0660", "0666", "0668", "0669", "0680",
        "0686", "0688", "0689", "0696", "0698", "0699", "0800", "0806", "0808", "0809", "0860", "0866",
        "0868", "0869", "0886", "0888", "0889", "0890", "0896", "0898", "0899", "0900", "0906", "0908",
        "0909", "0966", "0968", "0969", "0980", "0986", "0988", "0989", "0990", "0996", "0998", "0999",
        "6000", "6006", "6008", "6060", "6066", "6068", "6069", "6080", "6086", "6088", "6089", "6090",
        "6096", "6098", "6099", "6600", "6606", "6608", "6609", "6660", "6666", "6668", "6669", "6680",
        "6686", "6688", "6689", "6690", "6696", "6698", "6800", "6806", "6808", "6809", "6860", "6866",
        "6868", "6869", "6880", "6886", "6888", "6890", "6896", "6898", "6899", "6900", "6906", "6908",
        "6909", "6960", "6966", "6968", "6980", "6986", "6988", "6989", "6990", "6996", "6998", "6999",
        "8000", "8006", "8009", "8060", "8066", "8068", "8069", "8080", "8086", "8088", "8089", "8090",
        "8096", "8098", "8099", "8600", "8606", "8608", "8609", "8660", "8666", "8668", "8669", "8680",
        "8686", "8688", "8689", "8690", "8696", "8699", "8800", "8806", "8808", "8809", "8860", "8866",
        "8868", "8869", "8880", "8886", "8889", "8890", "8896", "8898", "8899", "8900", "8906", "8908",
        "8909", "8960", "8966", "8969", "8980", "8986", "8988", "8989", "8990", "8996", "8998", "8999",
        "9000", "9008", "9009", "9060", "9066", "9068", "9069", "9080", "9086", "9088", "9089", "9090",
        "9096", "9098", "9099", "9600", "9606", "9608", "9609", "9660", "9666", "9668", "9669", "9680",
        "9686", "9688", "9689", "9690", "9698", "9699", "9800", "9806", "9808", "9809", "9860", "9866",
        "9868", "9869", "9880", "9888", "9889", "9890", "9896", "9898", "9899", "9900", "9906", "9908",
        "9909", "9960", "9968", "9969", "9980", "9986", "9988", "9989", "9990", "9996", "9998", "9999"
    ]
}

/// The words for managing a Dexcom sensor from the phone, Tandem's Mobi app's.
public enum DexcomCopy {
    public static let transmitterTitle = "Transmitter ID"
    public static let transmitterVerify = "Verify Transmitter ID"
    public static let transmitterMismatch =
        "The Transmitter IDs you entered don't match. Please re-enter and try again."
    public static let transmitterSaved = "Transmitter ID saved."
    public static let transmitterNotSaved = "Unable to save transmitter ID"

    public static let startTitle = "Start Sensor"
    public static let sensorCodeInfo =
        "If you have a Sensor Code, enter it now.\n\nIf you do not have a Sensor Code, or have already started your "
        + "CGM session on a Dexcom app, tap “Skip”."
    public static let sensorCodeHint = "Sensor Code"
    public static let sensorCodeInvalid =
        "The Sensor Code you have entered is not valid. Please enter a valid Sensor Code."
    public static let readyToStart =
        "You are ready to start your CGM session. New sensor readings will display on your dashboard."
    public static let started = "Sensor session started."
    public static let unableToStartTitle = "Unable to Start Sensor"
    public static let unableToStart =
        "To connect the CGM sensor, mobile connection to the pump must be turned on. Make sure you are in range and "
        + "Bluetooth is on."

    public static let stopTitle = "Stop Sensor"
    public static let stopConfirm =
        "This will stop your CGM session. Once stopped, you cannot restart the sensor.\n\nPast sensor readings will "
        + "remain on the Dashboard.\n\nStop Sensor?"
    public static let stopConfirmAgain = "Are you sure? You cannot restart the sensor once it is stopped."
    public static let stopped = "Sensor session stopped."
    public static let notStopped = "Unable to stop sensor session."

    public static let g7Title = "Start G7 Pairing"
    public static let g7Info =
        "Find and enter the 4-digit pairing code on the applicator you used to insert the G7 sensor"
    public static let g7Code = "Pairing Code"
    public static let g7Verify = "Verify Pairing Code"
    public static let g7Invalid = "The Pairing Code you have entered is not valid. Please enter a valid Pairing Code."
    public static let g7Pairing = "Pairing pump with sensor"
    public static let g7Paired = "Dexcom G7 CGM Paired"
    public static let g7NotStartedTitle = "Sensor Session Not Started"
    public static let g7NotStarted =
        "Your sensor has been activated but there was a problem connecting the pump to the sensor."
    public static let timeOutTitle = "Time Out"
    public static let timeOut = "An error has occurred due to unstable Bluetooth connection."
}
