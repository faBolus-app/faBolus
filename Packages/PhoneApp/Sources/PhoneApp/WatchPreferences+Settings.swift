import RemoteHost
import faBolusCore

extension AppSettings {
    /// What every remote takes from the stored settings the phone's own screens read: the glucose unit, the bolus
    /// and carb steps, the chart bounds, the plot style and the correction answer are one setting each, on all.
    private var sharedPreferences: WatchPreferences {
        var p = WatchPreferences()
        p.bolusIncrementUnits = bolusIncrement
        p.carbIncrementGrams = carbIncrement
        p.glucoseDisplayUnit = glucoseUnit.wireToken
        p.glucosePlotFloor = glucosePlotFloor
        p.glucosePlotCeiling = glucosePlotCeiling
        p.glucosePlotStyle = glucosePlotStyle.rawValue
        p.autoAcceptCorrection = autoAcceptCorrection
        p.oddCarbs = oddCarbs
        return p
    }

    /// The Mac's preferences: the phone's own, with no layout, which the Mac app keeps itself.
    public var macPreferences: WatchPreferences {
        var p = sharedPreferences
        p.bolusMode = defaultBolusMode.rawValue
        return p
    }

    /// The watch's preferences: the shared ones, and its own layout. The Pebble shows the same.
    public var watchPreferences: WatchPreferences {
        var p = sharedPreferences
        p.bolusMode = watchDefaultBolusMode.rawValue
        p.screenOrder = watchScreenOrder
        p.defaultScreen = watchDefaultScreen
        p.detailsOrder = watchDetailsOrder
        p.watchChartRanges = watchChartRanges
        p.complicationSlots = complicationSlots
        p.complicationLabels = complicationNames
        p.glucosePlotFloorSmall = watchPlotFloor
        p.glucosePlotCeilingSmall = watchPlotCeiling
        p.muteOneWayNotice = muteWatchOneWayNotice
        p.clock = watchClock
        p.clockAfterBolus = watchClockAfterBolus
        return p
    }

    /// The access context every dose and the watch's config are judged by, for a pump with `capabilities`. It lets a Mac
    /// bolus when any may; `remoteSettings` judges each Mac's own requests by its own switch, before the session sees one.
    public func access(capabilities: PumpCapabilities) -> AccessPolicy.AccessContext {
        AccessPolicy.AccessContext(
            phoneReadOnly: phoneReadOnly, remotesReadOnly: remotesReadOnly, capabilities: capabilities,
            garminBolusEnabled: garminBolusEnabled && !garminPaused, liveActivityBolusEnabled: liveActivityBolusEnabled,
            macBolusEnabled: !macsMayBolus.isEmpty, pebbleBolusEnabled: pebbleBolusEnabled && !pebblePaused)
    }

    /// Whether the user has paused this remote.
    public func isPaused(_ peer: RemotePeer) -> Bool {
        switch peer {
        case .watch: return garminPaused
        case .pebble: return pebblePaused
        default: return false
        }
    }

    /// What a remote's host needs from the settings.
    public func remoteSettings(
        for peer: RemotePeer, capabilities: PumpCapabilities, freshness: FreshnessThresholds
    ) -> RemoteSettings {
        var access = access(capabilities: capabilities)
        access.macBolusEnabled = peer.macSlot.map(macsMayBolus.contains) ?? false
        var preferences = peer.macSlot == nil ? watchPreferences : macPreferences
        // The phone goes quiet on purpose, which the watch would otherwise take for a fault and ask to be restarted.
        if isPaused(peer) { preferences.muteOneWayNotice = true }
        return RemoteSettings(
            access: access, remoteSizeLimitUnits: remoteBolusLimitUnits, preferences: preferences,
            freshness: freshness, paused: isPaused(peer))
    }
}
