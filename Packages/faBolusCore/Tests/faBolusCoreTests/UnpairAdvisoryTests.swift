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
        #expect(warning.contains("Tandem's app"))
    }

    @Test func tslimAndUnknownDoNotRequireThePad() {
        for model in [PumpModel.tslimX2, .unknown] {
            #expect(!UnpairAdvisory.requiresChargingBaseToRepair(model))
            #expect(UnpairAdvisory.chargingPadWarning(for: model) == nil)
        }
    }

    /// The offline fallback: when the snapshot model is `.unknown` (disconnected), the persisted Mobi flag
    /// decides the warning.
    @Test func resolvedModelPrefersSnapshotThenFallsBackToStoredSignal() {
        // A known snapshot model always wins, regardless of the stored flag.
        #expect(UnpairAdvisory.resolvedModel(snapshotModel: .mobi, storedIsMobi: false) == .mobi)
        #expect(UnpairAdvisory.resolvedModel(snapshotModel: .tslimX2, storedIsMobi: true) == .tslimX2)
        // Snapshot unknown ⇒ the offline signal decides — so a disconnected Mobi STILL warns.
        #expect(UnpairAdvisory.resolvedModel(snapshotModel: .unknown, storedIsMobi: true) == .mobi)
        #expect(UnpairAdvisory.resolvedModel(snapshotModel: .unknown, storedIsMobi: false) == .tslimX2)
        // Never recorded ⇒ unknown ⇒ no warning (no false charging-pad claim).
        #expect(UnpairAdvisory.resolvedModel(snapshotModel: .unknown, storedIsMobi: nil) == .unknown)
        #expect(
            UnpairAdvisory.requiresChargingBaseToRepair(
                UnpairAdvisory.resolvedModel(snapshotModel: .unknown, storedIsMobi: true)))
    }
}
