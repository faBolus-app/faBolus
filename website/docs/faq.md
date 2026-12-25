# FAQ

??? question "Is this an official Tandem or Dexcom product?"
    No. faBolus is an independent, open-source project, not affiliated with Tandem Diabetes Care or
    Dexcom. It is experimental, not a medical device and not FDA-cleared. See [Safety](safety.md).

??? question "Is this controlX2?"
    No. faBolus is its own app. Its pump library, TandemKit, is a Swift port of James Woglom's
    pumpX2, the reverse-engineering controlX2 also builds on.

??? question "Which pumps work?"
    The Tandem t:slim X2, with either the 6-digit or the 16-character pairing code, and the Tandem Mobi
    (firmware API 3.8 up to below 4.0). The Mobi support was built mostly against a
    simulated pump and has been only partly tested on a real Mobi. The watch, a Mac and the Live Activity bolus a Mobi
    too.

??? question "Does it change my pump's settings?"
    On a t:slim, no: it reads them. The only commands it sends that change anything are a bolus, a cancel,
    the carbs and glucose that go with a bolus, and clearing an alert you choose to clear.

    A Mobi has no screen of its own, so faBolus also manages it, when you ask: temp rates,
    stopping and resuming insulin, loading a cartridge, Exercise and Sleep, sleep schedules, personal profiles,
    delivery limits, Control-IQ settings, the pump button's bolus, the pump's alerts, reminders and sounds, and the Dexcom
    sensor. On its own it only keeps the pump's clock on the phone's time. See
    [Managing a Mobi](operate/mobi-settings.md).

??? question "Can I use faBolus and another pump app at the same time?"
    No. The pump pairs with one app at a time, and switching needs a new pairing each time: a new code on a t:slim,
    the charging pad on a Mobi. See
    [Pair your pump](setup/pairing.md#using-another-app).

??? question "Can faBolus get glucose without the pump?"
    Yes, as a backup: Dexcom Share, or a G6 or G7 read directly alongside the Dexcom app. It's used only
    while the pump's reading is old or missing. See [Backup CGM](setup/cgm.md).

??? question "Does it work with Nightscout?"
    Yes, one way: faBolus can send your pump's records to your own Nightscout site. It takes nothing back, and nobody
    can bolus through it. See [Nightscout](setup/nightscout.md).

??? question "Does it show mmol/L?"
    Not in this version: glucose is in mg/dL.

??? question "Do I need to be a programmer to build it?"
    No. The [build guide](build/index.md) walks through every step, with the few Terminal commands
    written out.

??? question "Do I need to pay Apple?"
    No. A free Apple account works, but the app has to be installed again every 7 days. The paid Apple
    Developer Program makes an install last a year and allows Time Sensitive notifications.

??? question "Does the Garmin talk to the pump?"
    No. The watch asks the phone, and the phone checks the request and talks to the pump. See
    [Garmin watch](remotes/garmin.md).

??? question "Is there a Mac app?"
    Yes, a menu bar app. It shows glucose and pump status, and can cancel a bolus or, once you allow it, ask the
    iPhone for one. It talks only to the iPhone, over encrypted Bluetooth. See [Mac](remotes/mac.md).

??? question "Can I ask Siri for my glucose?"
    Yes. faBolus's status is in Siri and the Shortcuts app; those actions only read. See
    [Siri and Shortcuts](remotes/siri-shortcuts.md).

??? question "Which watches work?"
    The Garmin Venu 3S, the one Garmin the app is built and tested for, and an
    [Apple Watch](remotes/apple-watch.md) on watchOS 11 or later, as an optional part of the build that hasn't been tried
    on a real watch yet.

??? question "Can the Apple Watch work without the iPhone?"
    Only to look at glucose, from [the Dexcom sensor or Dexcom Share](remotes/apple-watch.md#dexcom), if you turn that on. Everything else, and every
    bolus, needs the iPhone: watchOS doesn't let an app keep a pump connected all day.

??? question "Can a widget or the Live Activity bolus?"
    The widgets can't: they show glucose and status. The Live Activity can, once you allow it in
    **Settings → Bolus → Where you can bolus**, with the watch's steps: the amount, a review, then 1, 2, 3. See
    [Widgets and Live Activity](remotes/iphone-widgets.md#bolusing-from-the-live-activity).

??? question "Can I bolus by carbs?"
    Yes, on the phone, the watch, a Mac and the Live Activity. The suggestion uses your pump's carb ratio, correction factor,
    target and active insulin, read from the pump. See [Bolus and cancel](operate/bolus.md).

??? question "How do you know the pump messages are right?"
    Every message TandemKit builds is tested byte for byte against pumpX2's reference implementation.
