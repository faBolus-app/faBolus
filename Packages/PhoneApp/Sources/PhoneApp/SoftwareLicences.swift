import Foundation

/// One third-party component the app is built from, with its licence, for the in-app licence list. The list is
/// the shipped rows of `docs/THIRD_PARTY.md` and `docs/SBOM.md`: test-only packages, test fixtures and the docs site
/// aren't in the app, so they aren't listed.
public struct SoftwareComponent: Sendable, Hashable, Identifiable {
    public enum Licence: Sendable, Hashable {
        case mit
        case apache2OrGPL2
        case ccBySA3
        case proprietary(String)

        public var name: String {
            switch self {
            case .mit: return "MIT License"
            case .apache2OrGPL2: return "Apache License 2.0, or GPL 2.0 or later"
            case .ccBySA3: return "CC BY-SA 3.0"
            case .proprietary(let owner): return "Proprietary (\(owner))"
            }
        }

        /// Where the licence's full text is published, for a licence whose text the app doesn't carry.
        public var textURL: URL? {
            switch self {
            case .mit, .proprietary: return nil
            case .apache2OrGPL2: return URL(string: "https://www.apache.org/licenses/LICENSE-2.0")
            case .ccBySA3: return URL(string: "https://creativecommons.org/licenses/by-sa/3.0/")
            }
        }
    }

    public let name: String
    /// The copyright line, as the component carries it.
    public let copyright: String
    public let licence: Licence
    /// What faBolus took from it and where it comes from.
    public let use: String
    public let source: String

    public var id: String { name }

    public init(name: String, copyright: String, licence: Licence, use: String, source: String) {
        self.name = name
        self.copyright = copyright
        self.licence = licence
        self.use = use
        self.source = source
    }
}

/// faBolus's own third-party components and their licences. Not the pump maker's: faBolus ships none of Tandem's
/// software.
public enum SoftwareLicences {
    public static let title = "Software licences"
    public static let footer =
        "faBolus is open source under the MIT License. These are the third-party components it is built from, "
        + "each under its own licence."
    public static let licenceHeader = "Licence"
    public static let fullText = "Full licence text"

    public static let components: [SoftwareComponent] = [
        SoftwareComponent(
            name: "TandemKit", copyright: "Copyright (c) the TandemKit authors", licence: .mit,
            use: "The pump's Bluetooth link, pairing and messages.", source: "github.com/faBolus-app/TandemKit"),
        SoftwareComponent(
            name: "Mbed TLS", copyright: "Copyright The Mbed TLS Contributors", licence: .apache2OrGPL2,
            use: "The EC-JPAKE pairing in TandemKit.", source: "github.com/Mbed-TLS/mbedtls"),
        SoftwareComponent(
            name: "pumpX2 bolus calculator", copyright: "Copyright (c) 2022 James Woglom", licence: .mit,
            use: "Ported as faBolus's bolus calculator.", source: "github.com/jwoglom/pumpx2"),
        SoftwareComponent(
            name: "jwoglom's TandemKit recall check", copyright: "Copyright (c) 2024 James Woglom", licence: .mit,
            use: "The Mobi recall check, its copy of the FDA's recall list and its malfunction names.",
            source: "github.com/jwoglom/TandemKit"),
        SoftwareComponent(
            name: "LoopAlgorithm", copyright: "Copyright (c) 2024 LoopKit Authors", licence: .mit,
            use: "Glucose, insulin and carb effect math, without its dose recommendations.",
            source: "github.com/LoopKit/LoopAlgorithm"),
        SoftwareComponent(
            name: "Loop", copyright: "Copyright (c) 2015 Nathan Racklyeft, (c) 2016 LoopKit Authors", licence: .mit,
            use: "Missed meal detection, and the alarm and in-app alarm sound, adapted.",
            source: "github.com/LoopKit/Loop"),
        SoftwareComponent(
            name: "LoopKit", copyright: "Copyright (c) 2015 Nathan Racklyeft, (c) 2016 LoopKit Authors",
            licence: .mit,
            use: "Dose and pump status naming, bolus volume rounding and the alert interruption levels, adapted.",
            source: "github.com/LoopKit/LoopKit"),
        SoftwareComponent(
            name: "ShareClient", copyright: "Copyright (c) 2016 Mark Wilson", licence: .mit,
            use: "The Dexcom Share backup glucose source.", source: "github.com/LoopKit/dexcom-share-client-swift"),
        SoftwareComponent(
            name: "CGMBLEKit", copyright: "Copyright (c) 2015 Nathan Racklyeft", licence: .mit,
            use: "Reading a Dexcom G6 directly over Bluetooth.", source: "github.com/LoopKit/CGMBLEKit"),
        SoftwareComponent(
            name: "G7SensorKit", copyright: "Copyright (c) 2022 LoopKit Authors", licence: .mit,
            use: "Reading a Dexcom G7 directly over Bluetooth.", source: "github.com/LoopKit/G7SensorKit"),
        SoftwareComponent(
            name: "Stack Overflow answer 40278391", copyright: "Martin R", licence: .ccBySA3,
            use: "Reading a hex string as bytes, as CGMBLEKit carries it.",
            source: "stackoverflow.com/a/40278391"),
        SoftwareComponent(
            name: "Garmin Connect IQ Mobile SDK", copyright: "Copyright Garmin Ltd. or its subsidiaries",
            licence: .proprietary("Garmin"),
            use: "The link to a Garmin watch, in builds with the Garmin companion only.",
            source: "developer.garmin.com/connect-iq")
    ]

    /// The MIT License's permission notice, which every MIT component carries under its own copyright line.
    public static let mitText = """
        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and \
        associated documentation files (the "Software"), to deal in the Software without restriction, including \
        without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
        copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the \
        following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial \
        portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT \
        LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO \
        EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER \
        IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR \
        THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """
}
