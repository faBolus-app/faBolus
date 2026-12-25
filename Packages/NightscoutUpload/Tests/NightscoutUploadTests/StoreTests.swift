import Foundation
import Synchronization
import Testing
import faBolusCore

@testable import NightscoutUpload

private final class MemorySecrets: SecretStore {
    let values = Mutex<[String: String]>([:])
    func secret(for account: String) -> String? { values.withLock { $0[account] } }
    func setSecret(_ value: String?, for account: String) throws { values.withLock { $0[account] = value } }
}

/// What survives a relaunch, a disconnect and a new phone.
@Suite struct StoreTests {
    private let domain = "ns-\(UUID().uuidString)"
    private let secrets = MemorySecrets()

    private func store(_ secrets: MemorySecrets? = nil) throws -> NightscoutStore {
        NightscoutStore(defaults: try #require(UserDefaults(suiteName: domain)), secrets: secrets ?? self.secrets)
    }
    private func cleanUp() { UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain) }

    private func connect(_ store: NightscoutStore, _ address: String = "https://a.example") throws
        -> NightscoutStore.Saved
    {
        try store.connect(
            NightscoutConnection(
                site: try NightscoutSite(address),
                check: SiteCheck(version: "15.0.9", openToAnyone: false, lastDayIsFree: true), connectedAt: t0),
            token: try #require(NightscoutToken("fabolus-0123456789abcdef")))
    }

    @Test func aConnectionSurvivesARelaunch() throws {
        defer { cleanUp() }
        let made = try connect(try store())
        #expect(made.choices == UploadChoices())
        try store().save(everything())
        let loaded = try #require(try store().load())
        #expect(loaded.connection == made.connection && loaded.token == made.token && loaded.choices == everything())
        #expect(loaded.identity.name(record(1), .bolus) == made.identity.name(record(1), .bolus))
    }

    /// The token is a secret: nothing of it may be where the app's settings are.
    @Test func theTokenAndKeyAreOnlyInTheKeychain() throws {
        defer { cleanUp() }
        _ = try connect(try store())
        let saved = UserDefaults(suiteName: domain)?.persistentDomain(forName: domain) ?? [:]
        let text = saved.values.compactMap { $0 as? Data }.map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(text.contains("a.example") && !text.contains("0123456789abcdef"))
        #expect(!text.contains(secrets.secret(for: "identityKey") ?? "missing"))
    }

    @Test func theSwitchesStayForTheSameSiteAndStartOffForAnother() throws {
        defer { cleanUp() }
        let store = try store()
        _ = try connect(store)
        store.save(everything())
        #expect(try connect(store).choices == everything())
        #expect(try connect(store, "https://b.example").choices == UploadChoices())
    }

    /// A new phone restored from a backup has the settings and none of the Keychain's items. Going on as before would
    /// send the week again under new names, each bolus a second time.
    @Test func aRestoredPhoneStartsWithEverythingOff() throws {
        defer { cleanUp() }
        _ = try connect(try store())
        try store().save(everything())
        let empty = MemorySecrets()
        #expect(try store(empty).load() == nil)
        #expect(try connect(try store(empty)).choices == UploadChoices())
    }

    @Test func disconnectingForgetsTheTokenAndKeepsTheNames() throws {
        defer { cleanUp() }
        let store = try store()
        let made = try connect(store)
        try store.disconnect()
        #expect(store.load() == nil && secrets.secret(for: "accessToken") == nil)
        #expect(try connect(store).identity.name(record(1), .bolus) == made.identity.name(record(1), .bolus))
    }
}
