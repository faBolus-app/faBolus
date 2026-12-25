# Third-party components (faBolus)

By-name index of every third-party / vendored / ported component the faBolus Apple app ships or builds
against. This is a human summary; the **machine-checked** source of truth is [`SBOM.md`](SBOM.md)
(enforced by `scripts/check-sbom.sh`), the attribution prose is in [`NOTICE.md`](../NOTICE.md), and the upstream license
texts for ported code are in [`LICENSES/`](../LICENSES). faBolus
itself is MIT (see `LICENSE`).

| Component | License | Kind | Where |
|---|---|---|---|
| faBolusCore, faBolusDesign, HistoryStore, GlucoseSources, PumpSession, Alerts, RemoteProtocol, WatchLink, PeerLink, RemoteClient, HueLights, NightscoutUpload, PhoneApp | MIT (in-repo) | first-party package | `Packages/` |
| swift-snapshot-testing (+ swift-custom-dump, xctest-dynamic-overlay MIT; swift-syntax Apache-2.0) | MIT | test-only package dependency, never shipped | `ios/faBolusAppTests` (`project.yml`) |
| pumpx2 captured message bytes | MIT (© 2022 James Woglom) | copied as test fixtures (jwoglom/pumpx2 `456018a5`) | `Packages/PumpSession/Tests/PumpSessionTests/Support/Captures.swift` |
| pumpx2 bolus calculator (`BolusCalculator.java`) | MIT (© 2022 James Woglom) | ported (jwoglom/pumpx2 `456018a5`, as vendored in TandemKit); the test rows are its outputs, computed on the JVM | `Packages/faBolusCore` `BolusMath.swift`; `bolus_oracle_fixtures.jsonl` in `Packages/faBolusCore/Tests/faBolusCoreTests/Fixtures` and `Packages/RemoteProtocol/contract` |
| jwoglom/TandemKit Mobi recall check and the FDA's Mobi recall list | MIT (© 2024 James Woglom) | adapted (`RecalledPumpSerials.swift`) and copied (`fda_recalled_devices.tsv`, the FDA's Class 1 recall device list), jwoglom/TandemKit `6046258b`; its malfunction names copied too | `Packages/faBolusCore` `RecalledPumps.swift`, `Resources/fda_recalled_devices.tsv`, `PumpMalfunctionCopy.swift` |
| LoopAlgorithm (glucose, insulin and carb effect math) | MIT (© 2024 LoopKit Authors) | copied (LoopKit/LoopAlgorithm `aa0be3e`), dose recommendations left out; its tests ported with their fixtures | `Packages/GlucoseEffects` |
| Loop missed meal detection | MIT (© 2022 LoopKit Authors) | copied (LoopKit/Loop `ed1e894`); its tests ported with their fixtures | `Packages/MealDetection` |
| ShareClient | MIT | vendored (LoopKit/dexcom-share-client-swift `21d8657`), modified for Swift 6 | `Packages/ShareClient` |
| CGMBLEKit (G5/G6/ONE passive mode) | MIT (© 2015 Nathan Racklyeft) | copied (LoopKit/CGMBLEKit `c9e6c84`), trimmed to the passive read path; its message tests ported with their recorded fixtures | `Packages/DexcomBLE/G6`, `Packages/DexcomBLE/Sources/DexcomBLE` |
| Stack Overflow answer 40278391 by Martin R (hex string to `Data`) | CC BY-SA 3.0 | adapted, as CGMBLEKit carries it | `Data(hexadecimalString:)` in `Packages/DexcomBLE/Sources/DexcomBLE/Data.swift` |
| G7SensorKit (G7/ONE+) | MIT (© 2022 LoopKit Authors) | copied (LoopKit/G7SensorKit `aeaec95`), LoopKit dependencies removed; its message tests ported with their recorded fixtures | `Packages/DexcomBLE/G7` |
| LoopKit `DoseEntry`, `PumpManagerStatus` naming | MIT (© 2016 Nathan Racklyeft, © 2018 LoopKit Authors) | adapted (names and shape, rewritten; LoopKit `a5beee96`) | `Packages/faBolusCore` `DoseEntry.swift`, `PumpState.swift` |
| LoopKit bolus-volume rounding (`roundToSupportedBolusVolume`, `matchingOrTruncatedValue`) | MIT (© 2018, © 2020 LoopKit Authors) | adapted (the round-down rule and its tolerance, rewritten for a fixed step; LoopKit `a5beee96`) | `Packages/faBolusCore` `BolusVolume.swift` |
| Loop `CriticalAlertAlarmScheduler` and `CriticalAlertAudioPlayer` | MIT (© LoopKit Authors) | adapted (the AlarmKit alarm with the configured sound and its Stop intent handed back through a bridge, and the in-app playback session, rewritten; Loop `66a153d`, with the fixes of LoopKit/Loop #2520) | `Packages/Alerts` `AlarmSounding.swift`, `ios/faBolus/App` `AlarmStopIntent.swift` |
| LoopKit `Alert` interruption level and Loop `UserNotificationAlertScheduler` | MIT (© 2020 LoopKit Authors) | adapted (the interruption-level model and the notification-center protocol and request shape, rewritten; LoopKit `a5beee96`, Loop `5465bcd`) | `Packages/faBolusCore` `NotificationBroker.swift`, `Packages/Alerts` `NotificationScheduling.swift` |
| TandemKit | MIT | package dependency pinned to its release 0.24.0 (separate repo; vendors pumpx2-oracle MIT, tests only, and Mbed TLS `Apache-2.0 OR GPL-2.0-or-later`) | github.com/faBolus-app/TandemKit |
| Garmin Connect IQ Mobile SDK | proprietary (`LicenseRef-Garmin-Proprietary`) | binary xcframework, credential-gated | Garmin companion build only |
| Material for MkDocs header partial | MIT (© 2016-2025 Martin Donath) | copied (mkdocs-material 9.7.7) with the safety banner added; docs site only, not in the app | `website/overrides/partials/header.html` |

**Trademarks.** "faBolus" is a trademark of Zev Granowitz (the code is MIT; the name is not licensed).
Tandem, t:slim X2, Mobi, Control-IQ, Dexcom and Garmin are trademarks of their respective
owners; faBolus is independent and unaffiliated.
