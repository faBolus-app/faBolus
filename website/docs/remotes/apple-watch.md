# Apple Watch

The faBolus watch app shows your glucose and pump status and can ask the phone to bolus, cancel or clear an alert. It
never talks to the pump: the phone checks every request and sends the bolus. It needs **watchOS 11 or later**, and it is
an optional part of the build: see [Apple Watch (build)](../build/apple-watch-build.md).

!!! warning "Not yet tried on a real Apple Watch"
    The app has been tested against a simulated pump and in Apple's watch simulator only. Leave bolusing from it off until
    you have watched its values against the phone's for a while.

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

Touch and hold the watch face, tap **Edit**, and choose a faBolus complication: **Glucose**, **Active insulin**,
**Reservoir** or **Pump battery**. Glucose comes with the time it was read.

watchOS lets the phone refresh a complication only a few dozen times a day, so it can be behind. An old reading turns grey
and then `--` by itself, and the other values turn to `--`, never staying as a number that could pass for current.

faBolus's [Live Activity](iphone-widgets.md) shows in the watch's Smart Stack too, with or without the watch app.

## Bolus from the watch

Bolusing from the watch is **off** until you turn on **Apple Watch** in **Settings → Bolus → Where you can bolus** on the
phone. The phone asks you to confirm each time you turn it on. With **View only** on for the remotes, the watch can't
bolus at all.

<ol class="cx2-steps">
<li>Tap <strong>Bolus</strong>. The screen opens in <strong>Carbs</strong> or <strong>Units</strong>, as set on the phone. Tap that word to change it.</li>
<li>Set the amount with <strong>−</strong> and <strong>+</strong> or the Digital Crown. In carbs, the watch shows the dose it works out from the pump's settings as you go.</li>
<li>If the CGM reading is old, or a correction would change the dose, the watch asks which dose you want, and shows both.</li>
<li>Tap <strong>Deliver</strong>, then tap <strong>1 → 2 → 3</strong> in order. A wrong tap starts over.</li>
</ol>

The phone then checks the request as it does [the Garmin's](garmin.md#bolus-from-the-watch), and delivers it or refuses it
and says why. The line over the bolus button says what the bolus is doing, and for a minute how it ended. If the phone
refuses it, asks something, or can't tell what happened, the request's screen comes up with a buzz.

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

## The phone has to be nearby

The watch asks the phone, and the phone talks to the pump. Out of its range the watch keeps showing the last values with
their age, says **iPhone not connected**, and offers no bolus.
