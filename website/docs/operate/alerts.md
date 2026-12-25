# Alerts and notifications

Your pump sounds its own alarms and alerts, with or without a phone. A t:slim also shows them on its screen. faBolus
mirrors the pump's alerts on the phone and the watch but doesn't replace them, and adds its own notices for a few things
only it can see.

## Open alerts {#open-alerts}

Home shows the pump's open alerts, most urgent first, and the bell at the top opens the full list with any of faBolus's
own alerts that are showing. Each says who raised it, and in the list links to its settings. If the list is older than your
pump-status window, it says when it was read: check the pump for its current alerts.

## Your pump's alerts {#your-pumps-alerts}

Several alerts can warn of the same thing, and one low can set off all of them. faBolus never joins them: **Settings →
Alerts → Low glucose** lists each one, and **High glucose** and **Sensor problems** do the same.

| Alert | Who notices | When |
| --- | --- | --- |
| **Control-IQ low** | The pump | It expects a low within 15 minutes |
| **Low glucose** | The pump | Under the level you choose on the pump |
| **Fixed low** | The pump | At a level the pump fixes |
| **Falling** | The pump | Faster than the rate you choose on the pump |
| **Backup CGM urgent low** | This iPhone | 55 mg/dL or lower, only while the pump has no reading |

- **t:slim X2:** you clear its alerts on the pump, so you choose which ones the phone shows too. The pump sounds and shows
  them either way.
- **Mobi:** you clear its alerts in faBolus, so they always come and have no switch here. Each page lists the ones that
  **Always alert you**, such as Control-IQ's high and low and Fixed low, then the ones **You can change**: open one to set its
  level, or turn it off, on the pump itself.

## Clearing an alert from the phone

On a Mobi, **Clear** asks you first, then asks the pump to clear the alert, and alarms and malfunctions come up full screen: see
[Managing a Mobi](mobi-settings.md#alarms-and-alerts). The rest of this section is about a t:slim.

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

At first launch a short note explains what faBolus's notifications are and aren't; then iOS asks to allow them. One that
comes from the pump says **From your pump** under its title.

| Notification | When |
| --- | --- |
| **Bolus result** | A bolus finished, stopped, was refused, or its outcome is unknown. Can't be turned off. |
| **Pump disconnected** | The pump stayed out of reach for the delay you choose (immediately up to 30 minutes, or never), with reminders 15 and 30 minutes after the drop. |
| **Connection unstable** | The pump connected and dropped the link three times in a row without it holding. Being out of range doesn't count: that's **Pump disconnected**. Shown at most once every 4 hours. |
| **Backup CGM urgent low** | The [backup CGM](../setup/cgm.md) reads an urgent low while the pump's glucose is down. |
| **Pump problems & reminders** | The pump raised an alarm, reminder, malfunction or any other alert. |
| **Pump's glucose & sensor alerts** | The pump raised a low, high, rising, falling or sensor alert. |
| **Bolus not delivered** | A bolus couldn't be delivered. |
| **Remote bolus refused** | The phone refused a bolus request from the watch. |
| **Watch updates stopped** | Garmin's software on the iPhone stopped sending to the watch, and faBolus has to be closed and opened again. Shown in the settings once a Garmin watch is chosen. |
| **Bedtime check** | The [bedtime check](#bedtime-check) found something likely to alert overnight. Nothing happens until you turn on what starts it. |
| **Possible missed meal** | Glucose rose as if you ate without a bolus. Off until you turn it on: see [Possible missed meal](#possible-missed-meal). |
| **Pump clock set** | On a Mobi: faBolus set the pump's clock to the phone's, and by how much it moved. |
| **Focus and Shortcut problems** | On a Mobi: a Focus or a Shortcut asked for Exercise, Sleep or the pump's sounds, and it didn't happen. |

Turn each one on or off in **Settings → Alerts**, on the page for what it warns about. All are on by default, apart from
the possible missed meal. On a Mobi the pump's own always come.

## Turning all alerts off

**Settings → Alerts → Alerts on this iPhone** turns off every faBolus notification and alarm at once
but the bolus result, for when another app (Dexcom's, for example) already alerts you and you don't want
each alert twice. On a Mobi the switch is **faBolus's own alerts**, and the pump's alerts still come, because you clear
them here. On a t:slim, with it off:

- faBolus sounds no alarm and sends no notification for a pump alarm, a disconnect or an urgent low.
- The bolus result still comes, as it would with alerts on: a bolus delivered, stopped early or not
  delivered once its outcome was unknown, and the notice that a bolus may not have been delivered. It
  answers a bolus you gave, and no other app can tell you how it ended.
- The app and the watch still show the pump's status and glucose, and Home still lists the
  pump's alerts. faBolus's own notices (a disconnect, an urgent low) aren't listed anywhere, and the watch
  shows only bolus results.
- A bolus whose outcome is unknown still blocks the next bolus, with its banner in the app, until pump
  history settles it or you confirm it on the pump.

Turn it back on and what is still true is notified again.

A pump-alert notification has a **Clear** action when the phone may clear that alert (the same rule as
in the app, so not for an alert to clear on the pump, and never for a malfunction). From the Lock Screen
it clears the alert on the pump, even if faBolus wasn't running; it waits up to 20 seconds for the pump
to connect. If the pump doesn't clear it, the notification comes back saying to clear it on the pump.

## Focus and Time Sensitive

The bolus result, pump disconnected, connection unstable, the backup urgent low and the bedtime check
are sent as **Time Sensitive**, so they can come through a Focus, when the app was built with that capability (a
paid account, see [the build guide](../build/build-app.md#step-4-make-the-xcode-project)). Otherwise
they arrive as normal notifications. A t:slim sounds its own alarms, so for a t:slim faBolus sends each
alert once and uses no alarm or Critical Alert.

## Alerts that repeat until cleared {#alerts-that-repeat-until-acknowledged}

A pump without a screen of its own (a Mobi) can't sound its alarms where you
see them, so the phone does. For such a pump, faBolus repeats an alert (every 5 minutes unless you
choose otherwise) until you clear it, and sounds the most serious ones as an alarm through silent mode and Focus. A t:slim
never gets either: these settings don't appear for it.

| Alert | What it does |
| --- | --- |
| Pump alarm or malfunction, urgent low (backup CGM) | **Alarm**: repeats, and sounds through silent mode |
| Pump alert, CGM alert, bolus outcome unknown | **Repeat**: the notification comes again at the repeat interval, Time Sensitive |
| Pump reminder, everything else | **Once** |

Tap or swipe away the notification, stop the alarm, or tap **Clear** on Home. That stops the repeat and the alarm; the alert itself stays listed until it ends (a pump
alarm still needs dealing with). If it ends and comes back, it repeats again. While faBolus's quiet mode
silences an alert, it doesn't repeat. An alarm still sounds in quiet mode, since quiet mode follows a Focus
such as Sleep; set its kind to **Repeat** or **Once** to let quiet mode take it.

An alarm sounds on the first of these that iOS allows and you left on:

1. **Critical Alerts**: the notification itself sounds at full volume through the mute switch and
   Focus. This needs Apple's permission for the app, which faBolus has applied for and doesn't have yet,
   so no build uses it today.
2. **Alarms**: an iOS alarm (iOS 26 and later) that rings through the mute switch and Focus until you
   stop it, even with faBolus closed. faBolus asks for this when a pump that needs it is paired.
3. **Sound in the app**: faBolus plays the alarm sound itself, through the mute switch, at the phone's
   volume, for 30 seconds each time it repeats, and vibrates. Only while iOS lets faBolus run.

With none of them, the alert repeats as a Time Sensitive notification, which silent mode and a Focus can
hold.

In **Settings → Alerts → Repeats & alarms**, for such a pump:

- **Repeat until cleared** sets each kind to **Alarm**, **Repeat** or **Once**, and **Repeat every**
  sets how often a repeating alert comes again: 2, 5 (the default), 10 or 30 minutes, or **Don't
  repeat**. The app's own alarm sound plays its 30-second burst at each repeat. An alert already
  repeating keeps its interval until it's cleared; the next one uses the new interval.
- **Don't repeat** sends each alert once. An alarm still rings once: a Critical Alert or an iOS alarm
  rings until you stop it, and the app's own sound plays one 30-second burst. Nothing comes back, so an
  alarm you miss or don't clear isn't sounded again, and the pump has no screen to show it. You
  can still clear it on Home. A bolus whose outcome is unknown still repeats every 5
  minutes until it's settled or cleared, since it blocks the next bolus; set **Bolus result** to
  **Once** to stop that too.
- **Alarm sounds** turns each of the three on or off. Turning one off moves alarms to the next; an alarm
  already sounding moves at once.

Setting a kind to **Once**, or turning off the urgent low, stops an alarm that is sounding.

## Permissions {#permissions}

**Settings → Alerts → iPhone permissions** shows what iOS lets faBolus do:

| Row | What it means |
| --- | --- |
| **Notifications** | On, Off, or delivered quietly (no banner or sound). Without it, faBolus can't notify at all. |
| **Time Sensitive** | Lets the safety alerts through a Focus. "Not available in this build" without the capability. |
| **Critical Alerts** | "Not available in this build" until Apple grants faBolus the permission. |
| **Alarms** | Whether faBolus may set iOS alarms. "Needs iOS 26" on an older iPhone. **Allow alarms** asks. |
| **Sound in the app** | Whether faBolus can play its alarm sound itself. |

A warning shows when an alarm has nothing that rings with faBolus closed, for a pump whose alarms the
phone sounds, and the **iPhone permissions** row shows a warning sign.

To turn them on, open **iOS Settings → Apps → faBolus**:

- **Notifications**: **Allow Notifications** on, and **Time Sensitive Notifications** on.
- **Alarms** (iOS 26 and later): **Allow Alarms** on. If you declined when asked, this is the only place to
  turn it back on.
- **Critical Alerts**: under Notifications, once a build has the permission.

If notifications or Time Sensitive notifications are turned off for faBolus in iOS Settings, a banner in
the app says which, and what it means for your pump, with a button to open Settings.

## Quiet mode

Quiet mode lets you allow faBolus through your Sleep Focus without hearing everything. While it's on,
faBolus's notifications arrive silently in Notification Center (the watch doesn't vibrate), except the
kinds you let alert. The bolus result always alerts. Nothing is dropped: a quieted notification is
still in the list.

It quiets the iPhone and the watch, not the pump.

- **Settings → Alerts → Quiet now** turns it on by hand and asks how long: until you wake (the end of the pump's Sleep
  schedule, or the bedtime check's wake time), for 1 or 4 hours, until a time you pick, or until you turn it off.
- The Shortcuts actions **Turn On Quiet** and **Turn Off Quiet** do the same from [an automation](../remotes/siri-shortcuts.md#quiet).
- **Settings → Focus & Shortcuts → Quiet faBolus alerts** follows a Focus. Add faBolus's filter to the Focus in iOS Settings (**Focus →
  Sleep → Add Filter → faBolus**) and turn on **Quiet faBolus alerts**.
- **Settings → Alerts → Alerts while quiet** lists each kind of notification. **Bedtime check** and the backup CGM's urgent low
  are on by default. If you used faBolus before the urgent low was, Home asks you once.

While quiet mode is on, Home says so under the glucose, with **End** (or **Change**, when a Focus turned it on). Home also says when
all of faBolus's alerts are off.

Your pump's low alerts arrive silently on the iPhone in quiet mode, unless you let them through. The pump still sounds.

A notification already showing keeps how it arrived when quiet mode turns on or off, so turning it off
in the morning doesn't sound what came in the night. One not shown yet (a delayed alert) comes as quiet
mode is when it shows. The bedtime check's notice alerts while quiet, even from a Focus that turns on both,
since you'd otherwise miss it as you go to sleep; turn **Bedtime check** off there to have it come
silently too.

To have the ones you chose come through Sleep, allow faBolus in that Focus (or allow Time Sensitive
notifications in it).

## Possible missed meal

faBolus can tell you when your glucose rises as if you ate without a bolus, using Loop's missed meal detection on the
pump's history, your profile and the stored glucose. It's advice only: it never doses. Turn it on in
**Settings → Alerts → Meal & bedtime checks**. The notification's **Bolus** opens the bolus screen, empty
unless **Fill in the estimate** is on. The check is skipped while one of its inputs is missing or stale, and the
setting's **Status** says why.

## Bedtime check

When you go to bed, faBolus can check the pump for anything likely to alert before your wake time that
you can deal with now, and tell you in one notification what to do, such as "About 34 U left. At up to
2.5 U/h it could reach the pump's low-insulin level of 20 U around 2:45 AM. Fill the cartridge before
bed." It reads only what faBolus has already read from the pump and sends the pump nothing.

Set it up in **Settings → Alerts → Meal & bedtime checks → Bedtime check**:

- **Bedtime check** turns it on and off. Off, it keeps what you chose below.
- **Start the check when:** Control-IQ Sleep starts (by its schedule or by hand), a Focus turns on, or at
  a set time. Any of them; you're told at most once a night. For a Focus, turn on **Start the bedtime
  check** in **Settings → Focus & Shortcuts**, then add faBolus's filter to the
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
[assumptions](https://github.com/faBolus-app/faBolus/blob/main/docs/ASSUMPTIONS.md) #46.
