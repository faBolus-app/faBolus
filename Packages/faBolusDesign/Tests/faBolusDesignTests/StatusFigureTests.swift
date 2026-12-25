import Testing

@testable import faBolusDesign

/// The marks for insulin, glucose and the cartridge: no two things share one, and a cartridge never looks fuller or
/// emptier than it is in the ways that matter.
struct StatusFigureTests {
    static let all: [StatusFigure] =
        [
            .glucose, .activeInsulin, .bolus, .oldBolus, .insulinStopped, .basal, .controlIQ(on: true),
            .controlIQ(on: false)
        ]
        + [nil, 0, 0.1, 0.25, 0.5, 0.75, 1].map { .cartridge(level: $0) }

    @Test func everythingHasItsOwnMark() {
        #expect(Set(Self.all.map(\.name)).count == Self.all.count)
    }

    @Test func onlyAnEmptyCartridgeIsDrawnEmptyAndOnlyAFullOneFull() {
        #expect(StatusFigure.cartridgeLevel(0) == 0 && StatusFigure.cartridgeLevel(-0.1) == 0)
        #expect(StatusFigure.cartridgeLevel(0.001) == 10)
        #expect(StatusFigure.cartridgeLevel(0.999) == 75)
        #expect(StatusFigure.cartridgeLevel(1) == 100 && StatusFigure.cartridgeLevel(1.2) == 100)
    }

    @Test func aLevelBetweenIsTheNearestDrawn() {
        #expect(StatusFigure.cartridgeLevel(0.12) == 10)
        #expect(StatusFigure.cartridgeLevel(0.3) == 25)
        #expect(StatusFigure.cartridgeLevel(0.45) == 50)
        #expect(StatusFigure.cartridgeLevel(0.7) == 75)
    }

    /// An amount that isn't known shows no level at all.
    @Test func anUnknownLevelShowsNone() {
        #expect(StatusFigure.cartridge(level: nil).name == "cartridge")
        #expect(StatusFigure.cartridge(level: .nan).name == "cartridge")
    }

    @Test func voiceOverSaysWhetherControlIQIsOn() {
        #expect(StatusFigure.controlIQ(on: true).label == "Control-IQ on")
        #expect(StatusFigure.controlIQ(on: false).label == "Control-IQ off")
    }
}
