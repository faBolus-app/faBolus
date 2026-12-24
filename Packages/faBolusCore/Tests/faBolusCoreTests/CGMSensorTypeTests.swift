import Foundation
import Testing
@testable import faBolusCore

/// The sensor type's rules: the two types sent, the acknowledgement codes as refusals, and where the screen goes
/// once the pump takes one.
@Suite struct CGMSensorTypeTests {
    @Test func onlyG6AndG7AreSentWithTheirIds() {
        #expect(CGMSensorChoice.allCases.map(\.rawValue) == [1, 3])
        #expect(CGMSensorChoice(.g6) == .g6 && CGMSensorChoice(.g7) == .g7)
        #expect(CGMSensorChoice(.libre2) == nil && CGMSensorChoice(PumpCGMSession.Sensor.none) == nil)
        #expect(CGMSensorChoice(nil) == nil)
    }

    /// The cards follow the Dexcom feature set's G6 (0x02) and G7 (0x04) bits, and only a reply about that set.
    @Test func theCardsFollowTheDexcomFeatureBits() {
        #expect(DexcomFeatureSet.choices(replyIndex: 4, bitmask: 0x06) == [.g6, .g7])
        #expect(DexcomFeatureSet.choices(replyIndex: 4, bitmask: 0x02) == [.g6])
        #expect(DexcomFeatureSet.choices(replyIndex: 4, bitmask: 0x04) == [.g7])
        // G5, auto-calibration and graph smoothing say nothing about the cards.
        #expect(DexcomFeatureSet.choices(replyIndex: 4, bitmask: 0x01 | 0x08 | 0x10) == [])
        #expect(DexcomFeatureSet.choices(replyIndex: 6, bitmask: 0x06) == nil)
        #expect(DexcomFeatureSet.choices(replyIndex: 2, bitmask: 0x06) == nil)
    }

    @Test func theAcknowledgementCodesAreRefusals() {
        #expect(CGMSensorTypeRefusal(code: 0) == nil)
        #expect(CGMSensorTypeRefusal(code: 1) == .sessionRunning)
        #expect(CGMSensorTypeRefusal(code: 2) == .invalidType)
        #expect(CGMSensorTypeRefusal(code: 3) == .malfunction)
        #expect(CGMSensorTypeRefusal(code: 4) == .missingSupportPackage)
        #expect(CGMSensorTypeRefusal(code: 5) == .invalidScreenState)
        #expect(CGMSensorTypeRefusal(code: 6) == .unknown)
        #expect(CGMSensorTypeRefusal(code: 200) == .unknown)
    }

    /// A G6 goes back to its controls; a G7 to pairing with no session, its controls with one, and neither when
    /// the session hasn't been read.
    @Test func whereTheScreenGoesNext() {
        #expect(CGMSensorTypeNext.after(.g6, sessionRunning: nil) == .sensorControls)
        #expect(CGMSensorTypeNext.after(.g6, sessionRunning: false) == .sensorControls)
        #expect(CGMSensorTypeNext.after(.g7, sessionRunning: false) == .pairG7)
        #expect(CGMSensorTypeNext.after(.g7, sessionRunning: true) == .sensorControls)
        #expect(CGMSensorTypeNext.after(.g7, sessionRunning: nil) == .sessionUnknown)
    }

    /// Each refusal has its own words, except that a missing support package reads as an invalid type, and an
    /// unknown reason as none given.
    @Test func eachRefusalIsWorded() {
        let words = [CGMSensorTypeRefusal.sessionRunning, .invalidType, .malfunction, .invalidScreenState].map {
            CGMSensorTypeCopy.notChanged($0)
        }
        #expect(Set(words).count == 4)
        #expect(CGMSensorTypeCopy.notChanged(.missingSupportPackage) == CGMSensorTypeCopy.notChanged(.invalidType))
        #expect(CGMSensorTypeCopy.notChanged(.unknown) == CGMSensorTypeCopy.notChanged(nil))
    }

    /// The words for a taken type name the sensor the pump reports after it, not the one asked for.
    @Test func theTakenWordsNameThePumpsSensor() {
        #expect(CGMSensorTypeCopy.taken(.g6).contains(CGMSensorChoice.g6.name))
        #expect(CGMSensorTypeCopy.taken(.g7).contains(CGMSensorChoice.g7.name))
        #expect(CGMSensorTypeCopy.taken(.libre2) == CGMSensorTypeCopy.taken(.unknown(9)))
    }
}
