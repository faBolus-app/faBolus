# Apple Watch

The faBolus watch app shows your glucose and pump status and can ask the phone to bolus, cancel or clear an alert. It
never talks to the pump: the phone checks every request and sends the bolus. It needs **watchOS 11 or later**, and it is
an optional part of the build: see [Apple Watch (build)](../build/apple-watch-build.md).

!!! warning "Little tried on a real Apple Watch"
    It has run on one real watch, a Series 7 with watchOS 26, where it showed the phone's readings. Bolusing from it, its
    alerts and its complications have been tested only against a simulated pump and in Apple's watch simulator. Leave bolusing
    from it off until you have watched its values against the phone's for a while.

## The screens

Swipe up and down to move between them, or turn the Digital Crown. Choose which appear, their order and the one the app
opens on in **Settings → Connected devices → Apple Watch** on the phone.

| Screen | Shows |
| --- | --- |
| **Glance** | Glucose with its trend and age, and the bolus button |
| **Glucose only** | Glucose, without a bolus button |
| **Bolus button only** | Just the bolus button |
| **Alerts** | The open alerts; tap one to read it |
| **History plot** | Recent glucose; tap to step through the chart ranges you chose |
| **Details** | Rows you choose, such as active insulin, reservoir and battery |

When you open the app it shows the last values the phone left for it, with their age, and then asks the phone for new
ones. An old reading is grey, without its arrow, and `--` once it is too old to show. With your wrist down only the
reading and its age stay on the screen.

## On your watch face

Touch and hold the watch face, tap **Edit**, and choose a faBolus complication: **Glucose**, **Glucose chart**,
**Active insulin**, **Reservoir** or **Pump battery**. Glucose comes with the time it was read. The chart is a large
rectangular one and shows the last 3 hours.

watchOS lets the phone refresh a complication only a few dozen times a day, so it can be behind. faBolus spreads them out,
with fewer at night, and sends one early when glucose enters another range or has moved 20 mg/dL. Night is the pump's Sleep
schedule, or the bedtime check's times. An old reading turns grey
and then `--` by itself, and the other values turn to `--`, never staying as a number that could pass for current.

faBolus's [Live Activity](iphone-widgets.md) shows in the watch's Smart Stack too, with or without the watch app.

## Buttons outside the app {#controls}

With **watchOS 26 or later** you can add faBolus's buttons to the watch's Control Center, its Smart Stack or an Ultra's
Action button.

- **Bolus** opens the watch app at the bolus screen. It never sends a dose: you enter and confirm it there.
- **Quiet**, **Exercise** and **Sleep** are the iPhone's own [controls](siri-shortcuts.md#controls), which watchOS can offer
  on the watch too. A tap runs on the iPhone, which has to be nearby.

## Bolus from the watch

The watch is **View only** until you set **Apple Watch** to **Can bolus** in **Settings → Bolus → Where you can bolus** on the
phone, which asks you to confirm each time.

<ol class="cx2-steps">
<li>Tap <strong>Bolus</strong>. The screen opens in <strong>Carbs</strong> or <strong>Units</strong>, as set on the phone. Tap that word to change it.</li>
<li>Set the amount with <strong>−</strong> and <strong>+</strong> or the Digital Crown. In carbs, the watch shows the dose it works out from the pump's settings as you go.</li>
<li>If the CGM reading is old, or a correction would change the dose, the watch asks which dose you want, and shows both.</li>
<li>Tap <strong>Deliver</strong>, then turn the Digital Crown one whole turn, either way. The ring fills as you turn. If you stop short, it empties and you start over.</li>
</ol>

The dose isn't sent by what is left of the turn that set the amount: the Crown has to rest for a moment first. With VoiceOver or
Switch Control on, tap **1 → 2 → 3** in order instead.

The phone then checks the request as it does [the Garmin's](garmin.md#bolus-from-the-watch), and delivers it or refuses it
and says why. The line over the bolus button says what the bolus is doing, and for a minute how it ended. If the phone
refuses it, asks something, or can't tell what happened, the request's screen comes up with a buzz.

- **Ask for the passcode**, on the phone's Apple Watch page, is off at first. With it on, the watch asks for its passcode after
  the turn, unless it has stayed on your wrist since you unlocked it. A watch with no passcode then can't bolus, and
  with the watch's Wrist Detection off it asks every time. Cancelling never asks.
- If the phone can't be reached the watch says **Not sent**, and that request never goes later.
- If a request went and the phone hasn't answered, the watch says **Sending** and sends the same one again for up to 2
  minutes while the app is open. The phone delivers it at most once, and refuses it when it is older than that.
  **Cancel** stops it.
- A dose left on the confirm screen for 2 minutes runs out. So does one being entered if you leave the app for that long.
- While a bolus delivers, the button is **Cancel**. A cancel is never refused. If it couldn't be sent, the watch says so
  and where to stop the bolus instead.
- With a Mobi, the watch also offers an **extended bolus**, and the review of a bolus whose outcome is unknown.

## Alerts on the watch

iPhone sends faBolus's notifications on to the watch by itself while the phone is locked, as it does any app's. With the
watch app open, a new alert comes up as a card instead. Each alert is its own, and the watch app never posts a second
notification for one.

**Clear** is on the card when the phone can clear the alert (see
[Alerts](../operate/alerts.md#clearing-an-alert-from-the-phone)); closing the card clears nothing. An alarm that repeats
on the phone until it's acknowledged has to be answered with the card's button.

## When the phone isn't nearby

The watch asks the phone, and the phone talks to the pump. The two reach each other over Bluetooth, or over Wi-Fi when both
are on the same network, so another room is usually fine. Farther away the watch keeps showing the last values with their
age, says **iPhone not connected**, and offers no bolus.

### Glucose without the phone {#dexcom}

The watch can then read glucose by itself, in two ways. Both are off at first, under **Settings → Connected devices → Apple
Watch** on the phone.

| Turn on | Needs |
| --- | --- |
| **Read the Dexcom sensor** | A G7 or ONE+, with Dexcom's own app on the watch and **Direct to Apple Watch** set up in it. No phone, Wi-Fi or cellular |
| **Read Dexcom Share** | Your account saved under [Backup CGM](../setup/cgm.md#dexcom-share), whether or not you use that as a source, and Wi-Fi the watch knows or its own cellular |

!!! warning "Reading the sensor hasn't been tried on a watch yet"
    It is the reader faBolus uses on the iPhone, but whether watchOS lets it listen beside Dexcom's app the same way isn't
    known. If your readings in Dexcom's app start to drop out, turn it off.

faBolus only listens to the sensor: Dexcom's app does the signing in. The first time, open faBolus on the watch near the
sensor and keep it open for about 5 minutes. If Dexcom's app isn't reading the sensor on the watch, faBolus stops trying and
the **Details** screen says so. That screen shows how both ways are doing.

- A reading the watch got itself says **Sensor** or **Dexcom** beside its age. It shows only while the phone's own is old or the phone
  doesn't answer, and it turns grey and goes like any other.
- **It is for looking only.** The watch works out no dose from it, and can't bolus without the phone. Active insulin and
  everything else from the pump stay as the phone last sent them.
- **It brings no alerts.** For a low with the phone left behind, rely on the Dexcom app.
- The watch looks when you open the app. For the watch face it looks a few times an hour at most, when watchOS lets it.
- Your Dexcom username and password are copied to the watch's Keychain. Turning the switch off, or removing the account on the
  phone, deletes them from the watch: at once if its app is open, or else when it next hears from the phone. If you lose the
  watch, change your Dexcom password.
- If Dexcom refuses the sign-in the watch says so and stops trying, so that your account isn't locked. Save the account on
  the phone again.
