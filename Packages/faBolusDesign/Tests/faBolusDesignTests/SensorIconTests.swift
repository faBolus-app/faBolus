import Testing
import faBolusCore

@testable import faBolusDesign

/// Which CGM sensor is drawn, and what VoiceOver calls it.
struct SensorIconTests {
    @Test func theFigureFollowsTheSensorThePumpReports() {
        #expect(SensorFigure(PumpCGMSession.Sensor.g6) == .dexcomG6)
        #expect(SensorFigure(PumpCGMSession.Sensor.g7) == .dexcomG7)
        #expect(SensorFigure(PumpCGMSession.Sensor.libre2) == .libre2)
    }

    /// No session, a type the app doesn't know and nothing read yet never borrow another sensor's picture.
    @Test func anythingElseIsGeneric() {
        for sensor in [PumpCGMSession.Sensor.none, .unknown(9), nil] as [PumpCGMSession.Sensor?] {
            #expect(SensorFigure(sensor) == .generic)
        }
    }

    @Test func eachMenuChoiceHasItsOwn() {
        #expect(SensorFigure(CGMSensorChoice.g6) == .dexcomG6)
        #expect(SensorFigure(CGMSensorChoice.g7) == .dexcomG7)
    }

    /// VoiceOver uses the names the app's own text uses.
    @Test func voiceOverNamesTheSensor() {
        for choice in CGMSensorChoice.allCases {
            #expect(SensorFigure(choice).label == "\(choice.name) sensor")
        }
        #expect(SensorFigure.libre2.label == "Libre 2 sensor")
        #expect(SensorFigure.generic.label == "CGM sensor")
    }
}
