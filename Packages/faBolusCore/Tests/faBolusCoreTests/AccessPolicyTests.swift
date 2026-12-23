import Testing
@testable import faBolusCore

/// Pins AccessPolicy fail-closed behavior across every GatedPumpWrite × Surface: read-only,
/// the remote bolus settings, and capability gates.
@Suite struct AccessPolicyTests {
    typealias P = AccessPolicy
    typealias A = GatedPumpWrite
    typealias S = AccessPolicy.Surface

    /// Fully locked: both read-only flags on, a pump model that can't take a dose.
    /// No dose may be delivered on any surface.
    private var locked: P.AccessContext {
        P.AccessContext(
            phoneReadOnly: true, remotesReadOnly: true,
            capabilities: .unknown)
    }
    /// Fully permissive: no read-only, a model that can take every kind of dose. No real model offers
    /// an extended bolus in this release, so the set is built here.
    private static var everyDose: PumpCapabilities {
        var caps = DoseFixtures.under.capabilities
        caps.supportsExtendedBolus = true
        caps.acknowledgesAlertsOnDismiss = true
        caps.managementActions = Set(PumpManagementAction.allCases)
        return caps
    }
    private func openCtx() -> P.AccessContext {
        P.AccessContext(
            phoneReadOnly: false, remotesReadOnly: false,
            capabilities: Self.everyDose,
            // "Fully permissive" must set this explicitly now that the init default is
            // fail-closed (false); openCtx asserts a Garmin deliver is ALLOWED.
            garminBolusEnabled: true, liveActivityBolusEnabled: true, macBolusEnabled: true,
            pebbleBolusEnabled: true)
    }

    /// The Live Activity is a remote with its own opt-in: off by default, closed by either read-only switch,
    /// and not opened by the watch's opt-in. Cancel and dismiss stay open.
    @Test(arguments: FixturePump.allCases) func theLiveActivityIsARemoteWithItsOwnOptIn(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(S.liveActivity.isRemote)
            let watchOnly = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: Self.everyDose, garminBolusEnabled: true)
            #expect(
                P.evaluate(.deliverBolus, surface: .liveActivity, context: watchOnly).reason == .remoteBolusDisabled)
            #expect(
                P.evaluate(.deliverExtendedBolus, surface: .liveActivity, context: watchOnly).reason
                    == .remoteBolusDisabled)
            #expect(P.evaluate(.cancelBolus, surface: .liveActivity, context: watchOnly).allowed)
            #expect(P.evaluate(.dismissNotification, surface: .liveActivity, context: watchOnly).allowed)
            let liveActivityOnly = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: Self.everyDose,
                liveActivityBolusEnabled: true)
            #expect(P.evaluate(.deliverBolus, surface: .liveActivity, context: liveActivityOnly).allowed)
            #expect(
                P.evaluate(.deliverBolus, surface: .garmin, context: liveActivityOnly).reason == .remoteBolusDisabled)
            var readOnly = openCtx()
            readOnly.remotesReadOnly = true
            #expect(P.evaluate(.deliverBolus, surface: .liveActivity, context: readOnly).reason == .remotesReadOnly)
            var phoneReadOnly = openCtx()
            phoneReadOnly.phoneReadOnly = true
            #expect(P.evaluate(.deliverBolus, surface: .liveActivity, context: phoneReadOnly).reason == .phoneReadOnly)
            #expect(P.evaluate(.deliverBolus, surface: .garmin, context: phoneReadOnly).allowed)
        }
    }

    /// The Mac is a remote with its own opt-in: off unless a caller passes it on, not opened by another remote's
    /// and opening none, closed by the remotes' read-only switch. Cancel and dismiss stay open.
    @Test(arguments: FixturePump.allCases) func theMacIsARemoteWithItsOwnOptIn(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(S.mac.isRemote && S.mac.isPairedDevice)
            let others = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: Self.everyDose, garminBolusEnabled: true,
                liveActivityBolusEnabled: true)
            #expect(P.evaluate(.deliverBolus, surface: .mac, context: others).reason == .remoteBolusDisabled)
            #expect(P.evaluate(.deliverExtendedBolus, surface: .mac, context: others).reason == .remoteBolusDisabled)
            #expect(P.evaluate(.cancelBolus, surface: .mac, context: others).allowed)
            #expect(P.evaluate(.dismissNotification, surface: .mac, context: others).allowed)
            let macOnly = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: Self.everyDose, macBolusEnabled: true)
            #expect(P.evaluate(.deliverBolus, surface: .mac, context: macOnly).allowed)
            for other in [S.garmin, .liveActivity] {
                #expect(P.evaluate(.deliverBolus, surface: other, context: macOnly).reason == .remoteBolusDisabled)
            }
            var readOnly = openCtx()
            readOnly.remotesReadOnly = true
            #expect(P.evaluate(.deliverBolus, surface: .mac, context: readOnly).reason == .remotesReadOnly)
            #expect(P.evaluate(.cancelBolus, surface: .mac, context: readOnly).allowed)
        }
    }

    /// The Pebble too: another remote's opt-in doesn't open it, the Garmin watch's included, and its own opens
    /// no other.
    @Test(arguments: FixturePump.allCases) func thePebbleIsARemoteWithItsOwnOptIn(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            #expect(S.pebble.isRemote && S.pebble.isPairedDevice)
            let others = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: Self.everyDose, garminBolusEnabled: true,
                liveActivityBolusEnabled: true, macBolusEnabled: true)
            #expect(P.evaluate(.deliverBolus, surface: .pebble, context: others).reason == .remoteBolusDisabled)
            #expect(P.evaluate(.deliverExtendedBolus, surface: .pebble, context: others).reason == .remoteBolusDisabled)
            #expect(P.evaluate(.cancelBolus, surface: .pebble, context: others).allowed)
            #expect(P.evaluate(.dismissNotification, surface: .pebble, context: others).allowed)
            let pebbleOnly = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false, capabilities: Self.everyDose, pebbleBolusEnabled: true)
            #expect(P.evaluate(.deliverBolus, surface: .pebble, context: pebbleOnly).allowed)
            for other in [S.garmin, .liveActivity, .mac] {
                #expect(P.evaluate(.deliverBolus, surface: other, context: pebbleOnly).reason == .remoteBolusDisabled)
            }
            var readOnly = openCtx()
            readOnly.remotesReadOnly = true
            #expect(P.evaluate(.deliverBolus, surface: .pebble, context: readOnly).reason == .remotesReadOnly)
            #expect(P.evaluate(.cancelBolus, surface: .pebble, context: readOnly).allowed)
        }
    }

    /// An otherwise-permissive host still refuses a Garmin `deliverBolus` when that surface's bolus
    /// enable is OFF — and ONLY that surface + that action.
    @Test(arguments: FixturePump.allCases) func perSurfaceBolusEnableGatesGarminDeliverOnly(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let off = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false,
                capabilities: Self.everyDose,
                garminBolusEnabled: false)
            #expect(P.evaluate(.deliverBolus, surface: .garmin, context: off).reason == .remoteBolusDisabled)
            // Not this surface — the phone is unaffected by the per-surface remote flag.
            #expect(P.evaluate(.deliverBolus, surface: .phoneUI, context: off).allowed)
            // Not this action — a safety STOP (cancel) from the same remote is never blocked by this gate.
            #expect(P.evaluate(.cancelBolus, surface: .garmin, context: off).reason != .remoteBolusDisabled)
            // Enabled ⇒ the deliver is allowed (openCtx defaults the flag to true).
            #expect(P.evaluate(.deliverBolus, surface: .garmin, context: openCtx()).allowed)
        }
    }

    /// The per-surface remote-bolus enable gate must cover `.deliverExtendedBolus`, not only
    /// `.deliverBolus` — otherwise an extended bolus from a paired remote would bypass it.
    @Test(arguments: FixturePump.allCases) func extendedBolusIsGatedLikeNormalBolusOnRemotes(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let off = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false,
                capabilities: Self.everyDose,
                garminBolusEnabled: false)
            // Enable OFF ⇒ extended deliver denied on Garmin, exactly like a normal bolus.
            #expect(P.evaluate(.deliverExtendedBolus, surface: .garmin, context: off).reason == .remoteBolusDisabled)
            // Enabled ⇒ allowed (parity with normal bolus).
            #expect(P.evaluate(.deliverExtendedBolus, surface: .garmin, context: openCtx()).allowed)
        }
    }

    /// A context built WITHOUT the per-surface remote-bolus flag must default it fail-closed, so a
    /// future call site that forgets to thread it cannot silently arm Garmin bolusing.
    @Test(arguments: FixturePump.allCases) func accessContextDefaultsFailClosedForRemoteBolus(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            let c = P.AccessContext(
                phoneReadOnly: false, remotesReadOnly: false,
                capabilities: DoseFixtures.under.capabilities)  // remote-bolus flag OMITTED
            #expect(P.evaluate(.deliverBolus, surface: .garmin, context: c).reason == .remoteBolusDisabled)
            #expect(P.evaluate(.deliverBolus, surface: .phoneUI, context: c).allowed)  // phone unaffected
        }
    }

    @Test(arguments: FixturePump.allCases) func fullyLockedDeniesEveryDeliveryOnEverySurface(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            for a in A.allCases where a.gate == .ledgeredDelivery {
                for s in S.allCases {
                    #expect(
                        !P.evaluate(a, surface: s, context: locked).allowed,
                        "\(a.rawValue) on \(s.rawValue) must be denied when fully locked")
                }
            }
        }
    }

    /// Cancel is never blocked by a gate, and clearing an alert is low-risk, so even a fully
    /// locked context allows both everywhere. Acknowledging a malfunction and unpairing are never blocked
    /// either, but only the phone offers them.
    @Test(arguments: FixturePump.allCases) func fullyLockedStillAllowsCancelAndDismissOnEverySurface(
        _ pump: FixturePump
    ) {
        DoseFixtures.$under.withValue(pump) {
            var ctx = locked
            ctx.capabilities = Self.everyDose
            for a in A.allCases where a.gate == .alwaysAllowed {
                for s in S.allCases {
                    let decision = P.evaluate(a, surface: s, context: ctx)
                    if a.isPhoneOnly && s.isRemote {
                        #expect(decision.reason == .phoneOnly, "\(a.rawValue) on \(s.rawValue)")
                    } else {
                        #expect(decision.allowed, "\(a.rawValue) on \(s.rawValue) must stay available when locked")
                    }
                }
            }
            #expect(P.evaluate(.cancelBolus, surface: .garmin, context: locked).allowed)
            #expect(P.evaluate(.dismissNotification, surface: .liveActivity, context: locked).allowed)
        }
    }

    /// Managing the pump is the phone's alone, and the phone's read-only switch stops a management write
    /// that isn't always allowed.
    @Test func managementIsThePhonesAndReadOnlyStopsIt() {
        var ctx = openCtx()
        for s in S.allCases where s.isRemote {
            #expect(P.evaluate(.findMyPump, surface: s, context: ctx).reason == .phoneOnly)
            #expect(P.evaluate(.unpairOnPump, surface: s, context: ctx).reason == .phoneOnly)
            #expect(P.evaluate(.acknowledgeMalfunction, surface: s, context: ctx).reason == .phoneOnly)
            #expect(P.evaluate(.editPumpAlerts, surface: s, context: ctx).reason == .phoneOnly)
            #expect(P.evaluate(.debugPumpWrite, surface: s, context: ctx).reason == .phoneOnly)
            #expect(P.evaluate(.calibrateCGM, surface: s, context: ctx).reason == .phoneOnly)
        }
        ctx.phoneReadOnly = true
        #expect(P.evaluate(.findMyPump, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.setPumpClock, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.setTempBasal, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.stopTempBasal, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.setControlIQActivity, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.editSleepSchedule, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.editProfiles, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.activateProfile, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.editPumpAlerts, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.editDeliveryLimits, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.editControlIQSettings, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.editQuickBolus, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.debugPumpWrite, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.calibrateCGM, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
        #expect(P.evaluate(.unpairOnPump, surface: .phoneUI, context: ctx).allowed)
        #expect(P.evaluate(.acknowledgeMalfunction, surface: .phoneUI, context: ctx).allowed)
    }

    /// A t:slim takes none of the Mobi's management writes, and a Mobi takes each.
    @Test func managementNeedsAPumpManagedThatWay() {
        var ctx = openCtx()
        for caps in [PumpCapabilities.tslimX2, .unknown] {
            ctx.capabilities = caps
            for a in [
                A.findMyPump, .unpairOnPump, .acknowledgeMalfunction, .setPumpClock, .manageCGMSession, .suspendInsulin,
                .resumeInsulin, .cartridgeAndFill, .setTempBasal, .stopTempBasal, .setControlIQActivity,
                .editSleepSchedule, .editProfiles, .activateProfile, .editPumpAlerts, .editDeliveryLimits,
                .editControlIQSettings, .editQuickBolus, .calibrateCGM
            ] {
                #expect(P.evaluate(a, surface: .phoneUI, context: ctx).reason == .capabilityUnavailable, "\(a)")
            }
        }
        ctx.capabilities = .mobi
        for a in [
            A.findMyPump, .unpairOnPump, .acknowledgeMalfunction, .setPumpClock, .manageCGMSession, .suspendInsulin,
            .resumeInsulin, .cartridgeAndFill, .setTempBasal, .stopTempBasal, .setControlIQActivity, .editSleepSchedule,
            .editProfiles, .activateProfile, .editPumpAlerts, .editDeliveryLimits, .editControlIQSettings,
            .editQuickBolus, .calibrateCGM
        ] {
            #expect(P.evaluate(a, surface: .phoneUI, context: ctx).allowed, "\(a)")
        }
    }

    @Test(arguments: FixturePump.allCases) func fullyOpenAllowsEveryActionOnItsLocalSurface(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            // Sanity: not an always-deny. Every action passes from the phone UI when everything is permitted.
            for a in A.allCases {
                #expect(
                    P.evaluate(a, surface: .phoneUI, context: openCtx()).allowed,
                    "\(a.rawValue) should be allowed on phoneUI when fully open")
            }
        }
    }

    @Test(arguments: FixturePump.allCases) func cancelAndDismissBypassReadOnlyOnEverySurface(_ pump: FixturePump) {
        DoseFixtures.$under.withValue(pump) {
            var ctx = openCtx()
            ctx.phoneReadOnly = true
            ctx.remotesReadOnly = true
            for a in [A.cancelBolus, A.dismissNotification] {
                for s in S.allCases {
                    #expect(
                        P.evaluate(a, surface: s, context: ctx).allowed,
                        "\(a.rawValue) (safety STOP / clear) must stay available under read-only on \(s.rawValue)")
                }
            }
            // …but a real delivery IS blocked by the same read-only, per surface — including Garmin.
            #expect(P.evaluate(.deliverBolus, surface: .phoneUI, context: ctx).reason == .phoneReadOnly)
            #expect(P.evaluate(.deliverBolus, surface: .garmin, context: ctx).reason == .remotesReadOnly)
        }
    }

    /// Only a model that can take a dose receives one: a Mobi or an unknown pump is refused at
    /// the funnel, on every surface, while cancel and dismiss never need a capability.
    @Test func deliveryNeedsAModelThatCanTakeADose() {
        for caps in [PumpCapabilities.mobi, .unknown] {
            var ctx = openCtx()
            ctx.capabilities = caps
            for s in S.allCases {
                #expect(P.evaluate(.deliverBolus, surface: s, context: ctx).reason == .capabilityUnavailable)
                #expect(P.evaluate(.deliverExtendedBolus, surface: s, context: ctx).reason == .capabilityUnavailable)
                #expect(P.evaluate(.cancelBolus, surface: s, context: ctx).allowed)
                #expect(P.evaluate(.dismissNotification, surface: s, context: ctx).allowed)
            }
        }
        var tslim = openCtx()
        tslim.capabilities = .tslimX2
        #expect(P.evaluate(.deliverBolus, surface: .phoneUI, context: tslim).allowed)
        // No model offers an extended bolus in this release, so the room it has is closed.
        #expect(P.evaluate(.deliverExtendedBolus, surface: .phoneUI, context: tslim).reason == .capabilityUnavailable)
    }
}
