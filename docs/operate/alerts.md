# Alerts and notifications

Your pump alarms and alerts on its own screen, with or without a phone. faBolus mirrors the pump's alerts
on the phone and the watch as a convenience, and adds its own notices for a few things only it can see.

## The Alerts tab

The **Alerts** tab lists the pump's open alerts and alarms, most serious first, then any of faBolus's own
notices that are showing. If the list is older than your pump-status window, it says when it was read:
check the pump for its current alerts.

## Clearing an alert from the phone

Whether a t:slim acts on a clear sent from a phone isn't known yet for every pump, so faBolus learns it
from your pump:

- **Try clearing from phone** appears while it isn't known for your pump. faBolus sends one clear and
  reads the pump's alerts again. If the alert is gone, your pump clears; from then on its alerts offer
  **Clear**. If the alert is still there, the app says "The pump didn't clear it — clear it on the pump."
- **Clear** appears once your pump has accepted a clear.
- **Clear it on the pump** appears when the phone can't clear this alert.

A clear needs the pump connected. The same choice applies on the watch, except that the watch offers
Clear only once your pump has accepted one.

## Notifications

faBolus asks for permission to notify at first launch. After onboarding, a short note explains what its
notifications are and aren't.

| Notification | When |
| --- | --- |
| **Bolus result** | A bolus finished, stopped, was refused, or its outcome is unknown. Can't be turned off. |
| **Pump disconnected** | The pump stayed out of reach for the delay you choose (immediately up to 30 minutes, or never), with reminders 15 and 30 minutes after the drop. |
| **Connection unstable** | The pump connected and dropped the link three times in a row without it holding. Being out of range doesn't count: that's **Pump disconnected**. Shown at most once every 4 hours. |
| **Urgent low (backup CGM)** | The [backup CGM](../setup/cgm.md) reads an urgent low while the pump's glucose is down. |
| **Pump alerts & alarms** | The pump raised an alarm, alert, reminder or malfunction. |
| **CGM alerts & errors** | The pump raised a CGM alert. |
| **Bolus not delivered** | A bolus couldn't be delivered. |
| **Remote bolus refused** | The phone refused a bolus request from the watch. |
| **Bedtime check** | The [bedtime check](#bedtime-check) found something likely to alert overnight. Nothing happens until you turn on what starts it. |

Turn each one on or off in **Settings → Notifications**. All are on by default.

A pump-alert notification has a **Clear** action when the phone may clear that alert (the same rule as
in the app, so not for an alert to clear on the pump, and never for a malfunction). From the Lock Screen
it clears the alert on the pump, even if faBolus wasn't running; it waits up to 20 seconds for the pump
to connect. If the pump doesn't clear it, the notification comes back saying to clear it on the pump.

## Focus and Time Sensitive

The bolus result, pump disconnected, connection unstable, the backup urgent low and the bedtime check
are sent as **Time Sensitive**, so they can come through a Focus, when the app was built with that capability (a
paid account, see [the build guide](../build/build-app.md#step-4-make-the-xcode-project)). Otherwise
they arrive as normal notifications. faBolus doesn't use Critical Alerts.

If notifications or Time Sensitive notifications are turned off for faBolus in iOS Settings, a banner in
the app says so, with a button to open Settings.

## Quiet mode

Quiet mode lets you allow faBolus through your Sleep Focus without hearing everything. While it's on,
faBolus's notifications arrive silently in Notification Center (the watch doesn't vibrate), except the
kinds you let alert. The bolus result always alerts. Nothing is dropped: a quieted notification is
still in the list.

In **Settings → Notifications → Quiet mode**:

- **Quiet now** turns it on by hand.
- **Quiet during a Focus** follows a Focus. Add faBolus's filter to the Focus in iOS Settings (**Focus →
  Sleep → Add Filter → faBolus**) and turn on **Quiet faBolus alerts**.
- **Alert while quiet** lists each kind of notification. Only **Bedtime check** is on by default.

A notification already showing keeps how it arrived when quiet mode turns on or off, so turning it off
in the morning doesn't sound what came in the night. One not shown yet (a delayed alert) comes as quiet
mode is when it shows. The bedtime check's notice alerts while quiet, even from a Focus that turns on both,
since you'd otherwise miss it as you go to sleep; turn **Bedtime check** off there to have it come
silently too.

To have the ones you chose come through Sleep, allow faBolus in that Focus (or allow Time Sensitive
notifications in it).

## Bedtime check

When you go to bed, faBolus can check the pump for anything likely to alert before your wake time that
you can deal with now, and tell you in one notification what to do, such as "About 34 U left. At up to
2.5 U/h it could reach the pump's low-insulin level of 20 U around 2:45 AM. Fill the cartridge before
bed." It reads only what faBolus has already read from the pump and sends the pump nothing.

Set it up in **Settings → Bedtime check**:

- **Start the check when:** Control-IQ Sleep starts (by its schedule or by hand), a Focus turns on, or at
  a set time. Any of them; you're told at most once a night. For a Focus, add faBolus's filter to the
  Focus in iOS Settings (**Focus → Sleep → Add Filter → faBolus**) and turn on **Bedtime check**. Sleep
  counts only when faBolus sees it start, so a relaunch in the night that finds Sleep already on stays
  quiet. A set time checks when faBolus next runs within 15 minutes of it; if it doesn't run then, a
  notice says the check couldn't run.
- **Wake time:** a time, or the end of tonight's Control-IQ Sleep schedule.
- **Look at:**
  - **Insulin:** whether the cartridge reaches the pump's low-insulin alert level, or runs out, before the
    wake time. The overnight insulin is the higher of the pump's rate now and what it delivered over the
    same hours last night (basal and boluses), plus a quarter.
  - **Pump battery:** at or within 5 points of the low-power level you set (25% by default), or reaching
    it by the wake time. faBolus records the battery readings it gets, and the drain is the faster of what
    it measured over the same hours last night and over the last hours off the charger, plus a quarter;
    with too little recorded, 1.5% an hour. A pump on its charger is left alone.
  - **CGM sensor:** the pump showing a sensor-expiring or grace-period alert, or the session ending before
    the wake time (by the time left the pump reports for a G7 or a Libre 2, and for a G6 as a 10-day
    sensor from its start), and a G6 transmitter's battery reported expired or in error.
  - **Auto-Off:** on with a time shorter than the night.
- **Tell me:** the notification, and optionally an "all clear" when nothing needs doing. The watch gets it
  too, in short words that fit its screen: a line per thing ("Insulin low ~2:45 AM: fill the cartridge"),
  or only the facts when there is one, since the title says what to do. A value faBolus hasn't read
  within your pump-status window isn't guessed at: the notification says so, and to check on the pump.

With the notification off the check still runs. The [Hue lights](../setup/hue.md) can show it (the
**Bedtime check** color), and the **Bedtime Check** action in Shortcuts returns what it found (**Needs
Attention**, **Summary** and **Items**), so an automation can pass it on: for example, **When Sleep turns
on → Bedtime Check → If Needs Attention → Send Message**.

The thresholds and rates are faBolus's assumptions, not the pump's own; see
[UNVERIFIED-GUESSES](https://github.com/faBolus-app/faBolus/blob/main/docs/UNVERIFIED-GUESSES.md) #46.
