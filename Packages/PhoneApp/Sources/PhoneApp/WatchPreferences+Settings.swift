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

    /// The watch's preferences: the shared ones, and its own layout.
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

    /// The Apple Watch's preferences: the shared ones, and its own layout.
    public var appleWatchPreferences: WatchPreferences {
        var p = sharedPreferences
        let layout = appleWatchLayout
        p.bolusMode = layout.bolusMode.rawValue
        p.screenOrder = layout.screens
        p.defaultScreen = layout.opensOn
        p.detailsOrder = layout.details
        p.watchChartRanges = layout.chartHours
        p.glucosePlotFloorSmall = layout.plotFloor
        p.glucosePlotCeilingSmall = layout.plotCeiling
        return p
    }

    private func preferences(for peer: RemotePeer) -> WatchPreferences {
        if peer.macSlot != nil { return macPreferences }
        return peer == .appleWatch ? appleWatchPreferences : watchPreferences
    }

    /// The access context every dose and the watch's config are judged by, for a pump with `capabilities`. It lets a Mac
    /// bolus when any may; `remoteSettings` judges each Mac's own requests by its own switch, before the session sees one.
    public func access(capabilities: PumpCapabilities) -> AccessPolicy.AccessContext {
        AccessPolicy.AccessContext(
            phoneReadOnly: phoneReadOnly, remotesReadOnly: remotesReadOnly, capabilities: capabilities,
            garminBolusEnabled: garminBolusEnabled, liveActivityBolusEnabled: liveActivityBolusEnabled,
            macBolusEnabled: !macsMayBolus.isEmpty, appleWatchBolusEnabled: appleWatchBolusEnabled)
    }

    /// What a remote's host needs from the settings.
    public func remoteSettings(
        for peer: RemotePeer, capabilities: PumpCapabilities, freshness: FreshnessThresholds
    ) -> RemoteSettings {
        var access = access(capabilities: capabilities)
        access.macBolusEnabled = peer.macSlot.map(macsMayBolus.contains) ?? false
        return RemoteSettings(
            access: access, remoteSizeLimitUnits: remoteBolusLimitUnits,
            preferences: preferences(for: peer), freshness: freshness)
    }
}
