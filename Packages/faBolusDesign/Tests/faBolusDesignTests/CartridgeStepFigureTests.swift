import Testing

@testable import faBolusDesign

/// The loops for a cartridge change: which one shows when, as the drawings themselves are looked at, not tested.
struct CartridgeStepFigureTests {
    @Test func oneStepRepeats() throws {
        let figures = [CartridgeStepFigure.checkDrops]
        #expect(try #require(CartridgeStepPicture.moment(of: figures, after: 1.5)).time == 0.5)
        #expect(try #require(CartridgeStepPicture.moment(of: figures, after: 4.5)).time == 0.5)
    }

    @Test func stepsFollowEachOtherThenStartAgain() throws {
        let swap = [CartridgeStepFigure.removeCartridge, .insertCartridge]
        #expect(try #require(CartridgeStepPicture.moment(of: swap, after: 2)) == (.removeCartridge, 0.5))
        #expect(try #require(CartridgeStepPicture.moment(of: swap, after: 4)) == (.insertCartridge, 0))
        #expect(try #require(CartridgeStepPicture.moment(of: swap, after: 6)) == (.insertCartridge, 0.5))
        #expect(try #require(CartridgeStepPicture.moment(of: swap, after: 8)) == (.removeCartridge, 0))
    }

    @Test func nothingBreaksWithNoStepsOrAClockSetBack() throws {
        #expect(CartridgeStepPicture.moment(of: [], after: 1) == nil)
        #expect(try #require(CartridgeStepPicture.moment(of: [.placeSet], after: -3)).time == 0)
    }
}
