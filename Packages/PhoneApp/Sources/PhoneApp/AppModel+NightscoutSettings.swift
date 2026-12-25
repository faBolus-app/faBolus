import Foundation
import NightscoutUpload
import PumpSession
import faBolusCore

extension AppModel {
    /// Reads the profiles not in use and the settings no routine read brings, for the upload: once a day while its switch
    /// is on, as their own pages do when they open. Only on a pump set from the phone, whose reads those are, and only with
    /// faBolus on the screen and no bolus about, so a pump that answers one badly never does so unseen. Each only asks.
    func readSettingsForUpload() async {
        guard !readingSettingsForUpload, sceneActive == true, offersProfiles, offersPumpAlerts,
            pump.link == .connected, let active = pump.profile?.value.profileID
        else { return }
        guard let serial = await session.heldHistory?.pump,
            nightscout.needsSettings(pump: serial, activeProfile: active), await !bolusGoingOrUnsettled()
        else { return }
        readingSettingsForUpload = true
        defer { readingSettingsForUpload = false }
        guard await session.readSettingsForUpload() else { return }
        nightscout.settingsWereRead(pump: serial, activeProfile: active)
    }
}
