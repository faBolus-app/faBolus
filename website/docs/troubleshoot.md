# Troubleshooting

Common problems, by where you hit them. If yours isn't here, see the [FAQ](faq.md) or
[send feedback](feedback.md).

## Building the app

??? question "`xcodegen: command not found`"
    XcodeGen isn't installed, or Terminal doesn't know about Homebrew yet. Do
    [Install Homebrew and XcodeGen](build/xcode.md#step-3-install-homebrew-and-xcodegen) again, including
    the **Next steps** commands Homebrew prints, then open a new Terminal window.

??? question ""Failed to register bundle identifier" or "App Group is not available""
    The bundle ID is taken: every App ID and App Group is unique across Apple. Set your own
    `APP_BUNDLE_ID` in `LocalConfig.xcconfig` (see [Your details](build/build-app.md#your-details)), make
    the project again with `./scripts/generate-project.sh`, and reopen it.

??? question ""Signing requires a development team""
    No team is set. Put your Team ID in `LocalConfig.xcconfig` and make the project again, or pick your
    team under **Signing & Capabilities** for both **faBolus** and **faBolusWidgets**. If the file still
    has the example's `ABCDE12345`, replace it.

??? question "Package resolution fails, or a TandemKit or mbedTLS file is missing"
    Xcode's download of a library was interrupted. In Xcode choose **File → Packages → Reset Package
    Caches**, then **File → Packages → Resolve Package Versions**, and wait for it to finish. Check that
    the Mac is online: the libraries come from GitHub.

??? question "Garmin's SDK isn't found, or the build says Garmin: off"
    The folder must be exactly `Developer/vendor/connectiq-companion-app-sdk-ios-1.8.0`, two folders up
    from the app (see [Garmin's SDK](build/build-app.md#garmin-sdk)), and contain
    `ConnectIQ.xcframework`. Move it there and make the project again.

??? question "A build fails right after an update"
    Make the project again (`./scripts/generate-project.sh`), since files may have been added. If it
    still fails, choose **Product → Clean Build Folder** in Xcode and build again.

??? question "The app won't open any more"
    Its signing ran out: 7 days on a free account, a year on a paid one. Install it again; see
    [Keeping it running](build/updating.md).

## Pairing and connecting

??? question "The pump doesn't appear"
    - Mobi: put it on its charging pad, and see [Pair a Mobi](setup/pairing.md#pair-a-mobi).
    - t:slim X2: put the pump in pairing mode: **Options → Device Settings → Bluetooth Settings**, **Mobile
      Connection** on, then **Pair Device**.
    - Make sure faBolus may use Bluetooth: iPhone **Settings → faBolus → Bluetooth**.
    - Disconnect or unpair any other pump app: the pump connects to one app at a time.
    - Hold the phone next to the pump: faBolus lists only pumps close by.
    - Wait for **Search again** (after 2 minutes), then try once more.

??? question "Pairing fails"
    On a t:slim X2, Pair Device shows a new code each time. Enter the code the pump shows now, exactly: the 16-character
    code is case-sensitive. Keep the pump on its Pair Device screen until faBolus says it's paired: once the
    pump leaves that screen it drops the pairing, as it does a wrong code. Then try again.

??? question ""Connection unstable" or the pump keeps disconnecting"
    Keep the phone closer to the pump. The **Pump** tab says why the link last dropped. If it keeps
    happening, export diagnostics (**Settings → Help & data**) and [send them](feedback.md).

## Using it

??? question "Review is greyed out or a bolus is refused"
    The line under the dose says why: for example the pump isn't connected, a bolus is running, or an
    earlier bolus's outcome is unknown. For an unknown outcome, check the pump's history and use
    **I checked the pump** on Home; for a Mobi, review it in faBolus
    ([Bolus on a Mobi](operate/mobi-settings.md#bolus-on-a-mobi)). The pump also refuses a dose over its own maximum or without
    a cartridge.

??? question "A setting on a Mobi can't be changed"
    The line under it says why. The usual reasons: the pump isn't connected, a bolus is delivering, faBolus is still
    waiting for the pump to report the last change, the value hasn't been read recently, or view only is on.
    Exercise, Sleep and the sleep schedules also need Control-IQ on.

??? question "The suggested dose says it's waiting for the pump's settings"
    faBolus hasn't read the pump's bolus settings and active insulin yet, or they're too old. Keep the pump
    connected for a moment. You can still enter units.

??? question "Glucose is grey or shows "—""
    The reading is older than your freshness window, so it isn't shown as current. Check the CGM on the
    pump, or set up a [backup CGM](setup/cgm.md).

??? question "A cleared alert comes back"
    Some alerts come back while their cause lasts, such as a CGM high while glucose is still high. Clear
    them on the pump.

??? question "Notifications don't arrive, or don't come through a Focus"
    Check iPhone **Settings → Notifications → faBolus**; a banner in the app also says when they're off.
    Breaking through a Focus needs the Time Sensitive capability, which needs a paid account (see the
    [build guide](build/build-app.md#step-4-make-the-xcode-project)).

## Backup CGM

??? question "Dexcom Share doesn't connect"
    Check the username, password and region, and that Share is on in the Dexcom app. The phone needs
    internet.

??? question "The direct G6 or G7 doesn't get readings"
    Keep the Dexcom app installed, paired and running. For G6, check the transmitter ID, or clear it to
    use the pump's. The **Status** line says what's wrong. If it keeps failing, export the Dexcom Bluetooth
    log (**Settings → Help & data**) and [send it](feedback.md).

## Garmin watch

??? question "The Garmin page says Garmin isn't included"
    The app was built without Garmin's SDK. Add it ([Garmin's SDK](build/build-app.md#garmin-sdk)), make the
    project again and run it on the phone.

??? question "The watch says "Phone not connected" or "No reply from faBolus""
    The phone must be near the watch, with Bluetooth on and Garmin Connect running. Open faBolus on the
    phone. In **Settings → Connected devices → Garmin**, check the chosen watch, or choose it again in Garmin Connect.

    If the watch keeps saying **No reply from faBolus** with the phone beside it, Garmin's software on the iPhone
    may have stopped sending, which can happen when Bluetooth drops during a send. **Settings → Connected devices → Garmin** then
    says **Stuck**, and faBolus sends a notification. When no bolus is running, close faBolus from the app switcher
    and open it again: nothing else is known to clear it.

??? question "Link says "faBolus not installed on the watch""
    The watch app isn't installed, or it was built with a different app ID than the phone expects. Install
    it as in [Garmin watch (build)](build/garmin-build.md). If you used a private beta, make sure the phone
    app was built after `beta-build.sh` set your ID.

??? question "Alerts reach the watch late"
    With the watch app open, an alert should follow the phone's by a few seconds. With it closed, the phone's
    message wakes the watch app's background part, which posts a notification; if that wake doesn't happen, the
    watch asks the phone itself every five minutes, the shortest Garmin allows.

    To see where the time went, open **Settings → Help & data → Export diagnostics** soon after a late alert and
    look under **Watch link** for **Alerts for the watch**. Each line gives when the phone raised it, and how long
    after that it was sent and delivered.

    - **Delivered at once, seen late:** the wake didn't happen. Open the watch app once, which sets the wake up
      again.
    - **Not delivered, with "stalls" counting up:** Garmin's iPhone software can stop answering after Bluetooth
      drops during a send, until the app starts again. Close faBolus from the app switcher and open it again.

    Garmin Connect can also show the phone's own notifications on the watch, by a separate route: turn on Smart
    Notifications there and allow faBolus. You may then feel an alert twice.

??? question "The watch offers no bolus"
    Set **Garmin** to **Can bolus** in **Settings → Bolus → Where you can bolus** on the phone. The watch's bolus screen says what's stopping it.

??? question "A complication shows `--` or nothing"
    `--` means the value is too old to show. Open faBolus on the phone to refresh it. Garmin's stock faces
    may not show third-party complications; use a face that does, such as Face It.

## Apple Watch

??? question "There's no Apple Watch in Connected devices"
    The app was built without the watch app. Make the project again with it:
    [Apple Watch (build)](build/apple-watch-build.md).

??? question "Developer Mode isn't in the watch's settings"
    It appears once the Mac has seen the watch, and the Mac looks for it when the iPhone is plugged in:

    1. Wear the watch, unlocked and awake. On its charger it locks, and the Mac can't reach it.
    2. Unplug the iPhone from the Mac, wait a few seconds and plug it back in. Tap **Trust** on the watch if it asks.
    3. If you tapped Trust, unplug the iPhone and plug it in once more.
    4. Close **Settings** on the watch and open it again. Developer Mode is at the bottom of **Privacy & Security**.

??? question "Xcode can't sign the watch app"
    Your developer account has to know the watch. In Xcode, choose the watch as the device to run on, open **Signing &
    Capabilities** for **faBolusWatch**, and choose **Register Device** if it is offered. Then look at the same page for
    **faBolusWatchWidgets**.

??? question "Installing on the watch fails or times out"
    It goes over Wi-Fi and is slow. Keep the watch awake on your wrist, near the iPhone, and try again.

??? question "The watch says iPhone not connected, or No reply from faBolus"
    Keep the iPhone near, with Bluetooth on, and open faBolus on it once. An app you closed by swiping it away can't
    always be woken by the watch.

??? question "The complication is behind"
    watchOS allows only a few dozen updates a day. Open the watch app for the current reading. An old one turns grey, then
    `--`, by itself.
