import Testing
@testable import faBolusCore

/// The unpair advisory: a Mobi warns that pairing it again needs its charging pad, every time; a t:slim and an
/// unknown pump get no warning.
struct UnpairAdvisoryTests {

    @Test func mobiRequiresTheChargingPadAndSaysSo() throws {
        #expect(UnpairAdvisory.requiresChargingBaseToRepair(.mobi))
        let warning = try #require(UnpairAdvisory.chargingPadWarning(for: .mobi))
        #expect(warning.localizedCaseInsensitiveContains("charging pad"))
        #expect(warning.localizedCaseInsensitiveContains("pairing mode"))
        #expect(warning.contains("another app"))
    }

    @Test func tslimAndUnknownDoNotRequireThePad() {
        for model in [PumpModel.tslimX2, .unknown] {
            #expect(!UnpairAdvisory.requiresChargingBaseToRepair(model))
            #expect(UnpairAdvisory.chargingPadWarning(for: model) == nil)
        }
    }
}
