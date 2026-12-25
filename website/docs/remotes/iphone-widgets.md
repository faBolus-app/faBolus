# Widgets and Live Activity

Widgets and the Live Activity show what faBolus last published, with its age. The widgets can't reach the
pump: a tap opens the app. The Live Activity can also bolus, cancel a bolus and clear a pump alert, as the
watch can, if you allow it.

## Widgets

| Widget | Sizes | Shows |
| --- | --- | --- |
| **Glucose** | Lock Screen (inline, circular, rectangular) and small Home Screen | Glucose and trend, from the pump or the backup CGM, and its age. The rectangular one adds active insulin. |
| **Pump overview** | Medium Home Screen | Glucose, active insulin, reservoir and battery. |

To add one, touch and hold the Home Screen or Lock Screen, tap **Edit** (or **Customize** on the Lock
Screen), then **Add Widget**, and choose **faBolus**.

Widgets age their values on their own, with the same [freshness windows](../customize/settings.md#freshness)
as the app: an old glucose is greyed and then hidden, and old pump values show as "—". If faBolus stops
publishing for about 10 minutes, they show that no pump is connected.

## Live Activity

Glucose on the Lock Screen and in the Dynamic Island while faBolus runs, and wherever iOS shows your
iPhone's Live Activities: the Mac's menu bar, CarPlay and the Apple Watch Smart Stack. If you use
[faBolus for Mac](mac.md), you can [turn off the one on the Mac](mac.md#two-fabolus-items-in-the-menu-bar).

<figure class="cx2-shot phone" markdown="span">
  ![Live Activity settings](../assets/screenshots/live-activity-settings.png)
  <figcaption>Settings → Display → Live Activity</figcaption>
</figure>

The reading's age counts on in whole minutes ("now", "2 minutes ago"), never seconds. While the pump
delivers a bolus, from any source (its own screen, the phone, the watch or the Live Activity), the card says
"Bolusing 2.40 U" under the glucose, the Dynamic Island and the Mac's pill show the dose beside it, and
CarPlay and the Apple Watch show it under the curve, so someone in the car can see a bolus is going. The
pump reports the dose, not how much has gone in yet. It shows for up to 3 minutes after faBolus last read
the pump's bolus status (about once a minute while connected), so a bolus that ended while the phone lost
the pump doesn't stay up.

Turn it on in **Settings → Display → Live Activity**. It starts at once. iOS ends a Live Activity after 8 hours and
lets an app start one only while it's open, so each time you open faBolus it replaces one that's over an hour old. Shortly
before the 8 hours are up, faBolus ends it itself, and the card says **Open faBolus to restart it** rather than leave an
old reading up. If iOS has paused faBolus just then, the last reading stays, grayed, with its age. In **Live Activity**
you choose:

- **Style**: **Curve** (a full-width glucose curve, with a value of your choice in the top right),
  **Chips** (the number with a grid of values), or **Slim** (one short row). The Mac shows the same card
  when you click its menu-bar pill.
- **Chart hours**: 3, 6 or 8 hours. The card's chart button cycles it too.
- **Beside the glucose**: what the Dynamic Island and the Mac's menu-bar pill show next to the glucose:
  the trend arrow, the 30-minute change or active insulin. A ⚠ shows while a pump alert is open, and a
  bolus from the Live Activity shows its progress there instead.
- **Values below**: what it shows, in order, from glucose, active insulin, reservoir, pump battery, basal rate,
  Control-IQ, last auto-correction, pump connection (shown when it's down), 30-minute change, time in
  range and last bolus. The Dynamic Island shows the first ones that fit.
- **Chart lines**: axis lines, ticks, and the 70 and 180 mg/dL range lines.

To bolus from it, set **Live Activity** to **Can bolus** in
[Settings → Bolus → Where you can bolus](../customize/settings.md#where-you-can-bolus). It's **View only** at first, and
while this iPhone is. The largest bolus from other devices applies.

### Bolusing from the Live Activity

The steps are the watch's:

1. Tap **Bolus**. Choosing the dose works with the phone locked; iOS asks you to unlock at **1**, **2**, **3**.
2. Choose **Units** or **Carbs** with the mode button, and set the amount with − and + (by the phone's
   step) or −1/+1 U, −10/+10 g.
3. Tap **Review**. In carbs mode, a current glucose that changes the dose asks whether to correct, and a
   stale one the calculator may still use asks whether to include it. Each answer names its whole dose.
4. Tap **1**, **2** and **3** in order. A review expires after 90 seconds.
5. If the pump needs a confirmation (too many boluses, the max hourly bolus, low insulin), the Live
   Activity says so: **Go on** takes you back to 1, 2, 3.
6. The result follows: delivering with **Cancel**, then delivered, stopped, not delivered or outcome
   unknown. An unknown outcome blocks new boluses until it's settled, as everywhere else.

**Cancel** shows on the card whenever the pump has a bolus going, from any source, and needs no unlock.
**Go on** and **Clear** ask for an unlock too, as they change what the pump does.
The Dynamic Island shows where a bolus stands, with Cancel; the steps themselves are on the Lock Screen
card and the Mac's. CarPlay and the Apple Watch show the Live Activity without buttons.

### Pump alerts

The card shows the most severe open pump alert and how many there are. Tap it to read them one at a time.
**Clear** appears for an alert the watch could clear. The Live Activity never alerts by itself:
the app's notification is the alert.

### Updates

It updates with each new glucose, and with other values at most once a minute. If updates stop, for
example because faBolus was closed, it greys out as soon as its first value is too old, and old values
show as "—" rather than their last reading.
