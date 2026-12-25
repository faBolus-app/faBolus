import Testing
import faBolusCore

@testable import faBolusDesign

/// Which pump is drawn, and what VoiceOver calls it. That the pictures load is tested in the app, where Xcode compiles
/// the asset catalog.
struct PumpIconTests {
    @Test func theFigureFollowsThePairedPump() {
        #expect(PumpFigure(.tslimX2) == .tslimX2)
        #expect(PumpFigure(.mobi) == .mobi)
        #expect(PumpFigure(.unknown) == .neutral)
    }

    /// Nothing the app reads says a cartridge is tubeless, so no model may claim it.
    @Test func noModelIsDrawnTubeless() {
        #expect(!PumpModel.allCases.map(PumpFigure.init).contains(.mobiTubeless))
    }

    @Test func voiceOverNamesThePump() {
        #expect(PumpFigure.tslimX2.label == "t:slim X2 pump")
        #expect(PumpFigure.mobi.label == "Mobi pump")
        #expect(PumpFigure.mobiTubeless.label == "Tubeless Mobi pump")
        #expect(PumpFigure.neutral.label == "Pump")
    }
}
