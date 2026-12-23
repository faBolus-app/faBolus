#if DEBUG
import Foundation
import Testing

@testable import faBolusCore

/// The Debug menu's rules: the Mobi API window override, the developer writes' capability, their API floors and
/// the test request's parameters.
@Suite struct DeveloperMenuTests {
    static func api(_ major: Int, _ minor: Int) -> PumpAPIVersion { PumpAPIVersion(major: major, minor: minor) }

    static func mobi(_ api: PumpAPIVersion?, _ support: PumpSupport) -> PumpCapabilities {
        PumpCapabilities.derive(model: .mobi, apiVersion: api, features: [], support: support)
    }

    /// Off by default: Tandem's window, 3.8 up to below 4.0.
    @Test func noOverrideKeepsTheUsualWindow() {
        let support = PumpSupport.thisBuild
        #expect(support.mobiAPIWindowOverride == nil && !support.allowsDeveloperWrites)
        #expect(support.mobiAPIWindow == Self.api(3, 8)..<Self.api(4, 0))
        #expect(!MobiAPIWindowOverride().overrides)
        #expect(MobiAPIWindowOverride().window == Self.api(3, 8)..<Self.api(4, 0))
    }

    /// The highest version is included; either end left alone stays Tandem's; a highest below the lowest connects
    /// nothing.
    @Test func theWindowFollowsTheOverride() {
        #expect(MobiAPIWindowOverride(minimum: Self.api(3, 5)).window == Self.api(3, 5)..<Self.api(4, 0))
        #expect(MobiAPIWindowOverride(maximum: Self.api(4, 0)).window == Self.api(3, 8)..<Self.api(4, 1))
        #expect(MobiAPIWindowOverride(minimum: Self.api(3, 11), maximum: Self.api(3, 5)).window?.isEmpty == true)
        #expect(MobiAPIWindowOverride(minimum: Self.api(3, 5), unrestricted: true).window == nil)
    }

    /// Connecting and delivering alike follow the window in force.
    @Test func capabilitiesFollowTheWindowInForce() {
        var support = PumpSupport.thisBuild
        #expect(!Self.mobi(Self.api(3, 5), support).canConnect)
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(minimum: Self.api(3, 5))
        #expect(Self.mobi(Self.api(3, 5), support).canConnect && Self.mobi(Self.api(3, 5), support).canDeliverBolus)
        #expect(!Self.mobi(Self.api(4, 0), support).canConnect)
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(unrestricted: true)
        #expect(Self.mobi(Self.api(4, 0), support).canDeliverBolus)
        #expect(!Self.mobi(nil, support).canDeliverBolus, "a dose still needs the version known")
    }

    /// Only a Mobi in a build that turned them on has the developer writes; a t:slim never.
    @Test func theDeveloperWritesNeedTheSwitch() {
        var support = PumpSupport.thisBuild
        #expect(!Self.mobi(Self.api(3, 8), support).managementActions.contains(.developerWrites))
        #expect(!GatedPumpWrite.debugPumpWrite.hasRequiredCapability(in: Self.mobi(Self.api(3, 8), support)))
        support.allowsDeveloperWrites = true
        let mobi = Self.mobi(Self.api(3, 8), support)
        #expect(mobi.managementActions.contains(.developerWrites))
        #expect(GatedPumpWrite.debugPumpWrite.hasRequiredCapability(in: mobi))
        let tslim = PumpCapabilities.derive(model: .tslimX2, apiVersion: Self.api(3, 8), features: [], support: support)
        #expect(!GatedPumpWrite.debugPumpWrite.hasRequiredCapability(in: tslim))
    }

    /// Tandem's floors, compared as versions: a factory reset at 3.3 or later (4.0 too, which Tandem's own check
    /// refuses), shelf mode at 3.0 or later; an unknown version meets neither.
    @Test func theAPIFloors() {
        #expect(!DeveloperWrite.factoryReset.meetsMinimumAPI(Self.api(3, 2)))
        #expect(DeveloperWrite.factoryReset.meetsMinimumAPI(Self.api(3, 3)))
        #expect(DeveloperWrite.factoryReset.meetsMinimumAPI(Self.api(4, 0)))
        #expect(!DeveloperWrite.shelfMode.meetsMinimumAPI(Self.api(2, 5)))
        #expect(DeveloperWrite.shelfMode.meetsMinimumAPI(Self.api(3, 0)))
        #expect(!DeveloperWrite.factoryReset.meetsMinimumAPI(nil))
        #expect(DeveloperWrite.testRequest.meetsMinimumAPI(nil))
    }

    /// The battery override is test 1, the percent and the delay, then zeros, inside Tandem's slider ranges; any
    /// other test is one Tandem's app names.
    @Test func theTestRequests() {
        #expect(
            DeveloperTestRequest.batteryOverride(percent: 101, delaySeconds: 180)?.parameters == [1, 101, 180, 0, 0, 0])
        #expect(DeveloperTestRequest.batteryOverride(percent: 102, delaySeconds: 0) == nil)
        #expect(DeveloperTestRequest.batteryOverride(percent: 50, delaySeconds: 181) == nil)
        #expect(DeveloperTestRequest(parameters: [1, 2, 3]) == nil)
        #expect(DeveloperTestRequest(parameters: [4, 0, 0, 0, 0, 0])?.parameters.first == 4)
        // Only the tests Tandem's app names, 1 to 4, and a battery override no higher than its slider goes.
        #expect(DeveloperTestRequest(parameters: [0, 0, 0, 0, 0, 0]) == nil)
        #expect(DeveloperTestRequest(parameters: [5, 0, 0, 0, 0, 0]) == nil)
        #expect(DeveloperTestRequest(parameters: [1, 102, 0, 0, 0, 0]) == nil)
        #expect(DeveloperTestRequest(parameters: [1, 101, 0, 0, 0, 0]) != nil)
        #expect(DeveloperTestRequest(parameters: [2, .max, .max, .max, .max, .max]) != nil)
        #expect(1 << DeveloperTestRequest.featureBit == 0x4000_0000, "control feature set 2's last bit")
    }

    @Test func theDashboardSaysTheWindow() {
        #expect(DeveloperMenuCopy.windowInForce(nil) == "Every Mobi API version connects (Debug menu).")
        #expect(
            DeveloperMenuCopy.windowInForce(Self.api(3, 5)..<Self.api(4, 1))
                == "Mobi API 3.5 up to below 4.1 (Debug menu).")
        #expect(DeveloperMenuCopy.windowInForce(Self.api(3, 5)..<Self.api(3, 5)).hasPrefix("No Mobi"))
    }

    /// The overrides are never saved with the support.
    @Test func theSupportSavesNoOverride() throws {
        var support = PumpSupport.thisBuild
        support.allowsDeveloperWrites = true
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(unrestricted: true)
        let decoded = try JSONDecoder().decode(PumpSupport.self, from: JSONEncoder().encode(support))
        #expect(decoded == .thisBuild)
    }
}
#endif
