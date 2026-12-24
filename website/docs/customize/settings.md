# Settings

<figure class="cx2-shot phone" markdown="span">
  ![The Settings tab](../assets/screenshots/settings.png)
  <figcaption>Settings, grouped: the devices, then the app, then safety and help</figcaption>
</figure>

On a Mobi with both the Bolus and Actions tabs, **History** (the [logbook](../operate/logbook.md)) is at the top of
Settings, and **Shortcuts & workouts** appears.

## Pump

The paired pump's model, name and status, its API version, why the link last dropped, and the history sync.
**Pair a different pump or new code**, **Forget this pump** (on a Mobi, **Unpair this pump**) and **Sync history now**
are here. See [Pair your pump](../setup/pairing.md).

On a Mobi this page also has **Beep the pump** and the pump's own settings: personal profiles, Control-IQ, quick
bolus, delivery limits, sleep schedules, the pump's time and date, and pump information. See
[Managing a Mobi](../operate/mobi-settings.md).

## CGM

The **Backup CGM**: none, Dexcom Share, Dexcom G6 or Dexcom G7, with its status and a test. See
[Backup CGM](../setup/cgm.md). On a Mobi, a **Pump CGM** section above it manages the sensor the pump reads
([CGM on a Mobi](../operate/mobi-settings.md#cgm)).

## Alerts & sounds

| Row | What's there |
| --- | --- |
| **Pump alerts & reminders**, **Pump sounds & volume**, **CGM alerts** | On a Mobi only: the pump's own alerts, reminders and sounds, saved on the pump. See [Alerts and sounds on the pump](../operate/mobi-settings.md#alerts-and-sounds-on-the-pump) and [below](#pump-sounds). A t:slim's are set on the pump. |
| **Notifications** | **faBolus alerts** turns every faBolus notification and alarm off at once, except the bolus result (see [Turning all alerts off](../operate/alerts.md#turning-all-alerts-off)). Below it, one switch per kind of notification, all on by default, and a delay for **Pump disconnected**. **Permissions** shows what iOS allows (see [Permissions](../operate/alerts.md#permissions)). |
| **Quiet mode** | Brings notifications silently, by hand or during a Focus. See [Quiet mode](../operate/alerts.md#quiet-mode). |
| **Repeat & alarm sounds** | On a pump without its own screen: how each kind of alert repeats until acknowledged, how often, and what sounds an alarm. See [Alerts that repeat until acknowledged](../operate/alerts.md#alerts-that-repeat-until-acknowledged). |
| **Possible missed meal** | Off by default. See [Possible missed meal](../operate/alerts.md#possible-missed-meal). |
| **Bedtime check** | Off by default. See [Bedtime check](../operate/alerts.md#bedtime-check). |

The bolus result has no switch: it always comes and always alerts, even with faBolus alerts off or quiet.

### Pump sounds & volume {#pump-sounds}

On a pump without its own screen (a Mobi), **Alerts & sounds → Pump sounds & volume** sets the sounds the pump itself
makes, and its snooze. A t:slim's are set on the pump.

| Kind | Choices |
| --- | --- |
| Pump alarms, pump alerts, pump reminders, bolus, quick bolus | Loud, medium or low beep, or vibrate, each on its own |
| CGM alerts (all of them, urgent low included) | Beep, beep repeating lows, soft beep, or vibrate |

The pump keeps one sound for each kind, not one for each alert. The medium, low and soft beeps
haven't been tested on a real Mobi: after choosing one, make sure you hear it. faBolus's own alerts on the phone
keep their sounds whatever the pump is set to.

**Focus and Shortcuts** (off by default) lets a Focus or a Shortcut change them:

- **A Focus:** in iOS Settings, **Focus → your Focus → Add Filter → faBolus**, choose a sound for each kind you want
  changed and leave the rest at **No Change**. When the Focus ends, faBolus puts back what was there before, except
  what you changed meanwhile. If the pump is out of reach, it waits for it, and a notice tells you if they still
  aren't back after 15 minutes, as the pump may then be quieter than you expect.
- **A Shortcut:** the **Set Pump Sounds** action (see [Siri and Shortcuts](../remotes/siri-shortcuts.md#pump-sounds)).

## Bolus

| Setting | Options | Default |
| --- | --- | --- |
| Default mode | Carbs or Units | Carbs |
| Unit increment | 0.05, 0.1, 0.5, 1 or 2 U | 0.05 U |
| Carb increment | 1, 5, 10 or 15 g | 5 g |
| Tia mode | Carbs in odd numbers of grams only, rounding down or up | Off |
| Show the calculation | A breakdown under the suggested dose | On |
| Auto-accept corrections | Answer the calculator's correction question yes | Off |

The increments are the steps of the bolus screen, on the phone, the watch and the Mac.

**Tia mode** takes carbs only in odd numbers of grams, on the phone and every remote: a step or an entry
that lands on an even amount goes a gram down (or up, if you choose), so with a 5 g step you get 5, 9, 15, 19 g. A dose
with an even amount is refused from everywhere. Zero (a correction only) and carbs entered on the pump are unchanged.

When BG is above target the calculator asks whether to add a correction, and below it whether to reduce
the bolus. With **Auto-accept corrections** on, the answer is yes: the phone's bolus screen still shows
both doses with the corrected one chosen (tap the other to use it), and the watch and the Live Activity
don't ask. If the pump's reading at Confirm changes the doses, the phone says so before the new dose can be
confirmed. It answers only that question: a stale CGM reading or one the pump flags still adds no
correction, under 70 mg/dL the bolus is reduced as always, a dose you type yourself is sent as typed, and
every other check and the final confirmation are still asked. A watch app older than this setting keeps
asking.

## Display {#display}

<figure class="cx2-shot phone" markdown="span">
  ![Display settings](../assets/screenshots/display.png)
  <figcaption>Settings → Display: the chart, the dashboard and the freshness windows</figcaption>
</figure>

- **Chart:** show glucose, the active insulin (IOB) line, bolus bars, and basal and suspensions; the plot's ceiling and
  floor; unit labels; and the **Plot style**, Dots (the default) or Line. Every plot (the chart, the widgets, the
  Live Activity and the watch) draws in this style and range (the watch can have its own range). A reading
  above the ceiling or below the floor is drawn at that edge, marked so it can't pass for a reading at the
  edge: a hollow ring among dots, a dotted run in a line. A line doesn't join readings more than 15
  minutes apart. The readout says each reading's own value. On a Mobi, **Show the pump's CGM alert levels** draws the
  pump's high and low alert levels as dashed lines (off by default).
- **Statistics card:** time in range, average, GMI and variability over the last day. Off by default.
- **Details rows** and **Dashboard pills:** choose which appear and in what order. Drag to reorder, swipe
  to hide, tap a hidden one to add it back. The Details card shows exactly the rows you choose; one your
  pump hasn't reported shows "—".

Glucose is shown in mg/dL.

### Freshness {#freshness}

| Setting | Options | Default |
| --- | --- | --- |
| Glucose: mark stale after | 4, 5, 6, 8, 10, 15 or 20 min | 6 min |
| Glucose: then hide after | right away, 5 to 45 min later, or never | Never |
| Pump status (reservoir, battery, basal, Control-IQ): mark stale after | 5, 10, 15, 20, 30 or 60 min | 15 min |

A stale glucose is greyed and never fills a correction; after the hide delay it shows as "—". Stale pump
values show as "—". Age counts from when a value was measured. faBolus reads Control-IQ and the CGM sensor
session every 10 minutes, or sooner when the pump says they changed, so on the phone they're never marked
stale before 11 minutes, whatever this setting.

Two windows guard doses and can't be changed: active insulin expires after **5 minutes** and the pump's
bolus calculator settings after **15 minutes**. Every window here applies on the phone, the watch, the widgets and the
Live Activity alike.

## Live Activity

On or off, its style, fields and chart, and whether it may bolus. See
[Widgets and Live Activity](../remotes/iphone-widgets.md#live-activity).

## Watch

<figure class="cx2-shot phone" markdown="span">
  ![Watch settings](../assets/screenshots/watch-settings.png)
  <figcaption>Settings → Watch, in a build without Garmin's SDK</figcaption>
</figure>

| Section | What's there |
| --- | --- |
| **Garmin** | A page of its own; see below. |
| **Pebble** | A page of its own, for a Pebble that runs faBolus's own firmware, which isn't released: pairing it with the code it shows, the link's state, **Allow bolusing from the Pebble** (off by default, and pairing again turns it off) and **Forget this Pebble**. |
| **Watch, Mac and Live Activity view only** | Stops them from bolusing or changing the pump. Cancelling and clearing alerts still work. |
| **Bolus screen** | Default mode, Carbs or Units, and **After sending, show**: the bolus screen, or the clock screen where it [shows the bolus](../remotes/garmin.md#the-clock-screen). The increments are the phone's. |
| **Layout** | **Screens and chart:** the watch's screens and their order, the screen it opens on, its Details rows, what its [clock screen](../remotes/garmin.md#the-clock-screen) shows, the chart ranges a tap steps through (3, 6, 12, 24 hours), and optional chart bounds of its own. |

You can use both watches at the same time. The bolus screen and the layout are the same on both. Each has a switch
to use it with faBolus. Off, the watch stays paired but gets no readings or alerts and can't bolus; what it last showed
ages and then hides, and a cancel from it still works.

On the **Garmin** page:

| Section | What's there |
| --- | --- |
| **Garmin watch** | The chosen watch and the link's state; **Choose watch in Garmin Connect**; how to install the watch app (the build guide's [Garmin watch](../build/garmin-build.md) page); **Forget watch**. A build without Garmin's SDK says so here. |
| **Bolusing** | **Allow bolusing from the watch** (off by default, and it asks you to confirm each time you turn it on). Once it's on: **Limit remote bolus size**, from 1 to 20 U a dose, for every remote, and **Say when the phone can't hear the watch** (on by default; see below). |
| **Complications** | Up to three values besides glucose (active insulin, reservoir, pump battery, basal rate), and whether they show names such as "IOB 1.25" (off by default). |

Changes reach the watch at once if it's connected, or the next time it connects. See
[Garmin watch](../remotes/garmin.md).

The watch's messages can stop reaching the phone while the phone's still reach the watch (it happened
after installing the watch app over USB, until the watch was restarted). The watch notices when the phone
doesn't answer what it always answers, holds its bolus button with "Restart watch: phone can't hear", and
says the same on the Cancel button of a bolus on its way. **Say when the phone can't hear the watch** off
turns that notice and the hold off. A watch app older than this setting always shows it.

## Mac

Your paired Macs, up to four, each with the link's state, and **Pair another Mac**. Tap a Mac for **Allow bolusing
from this Mac** (off by default, for that Mac alone; it asks you to confirm each time you turn it on),
**Limit remote bolus size** and **Forget this Mac**. The size limit and the view-only switch are the same settings
as on the Watch page and cover every remote. See [Mac](../remotes/mac.md).

## Hue lights

Pairing with a Philips Hue bridge, the lights faBolus may color, and what they show by day and night. See
[Hue lights](../setup/hue.md).

## Shortcuts & workouts

On a Mobi: a guide to running Control-IQ's Exercise during an Apple Watch workout with a Shortcuts automation. See
[Siri and Shortcuts](../remotes/siri-shortcuts.md#exercise-and-sleep).

## Safety & privacy {#safety}

- **Read-only mode** makes this phone show the pump and CGM but not bolus: the Bolus tab is hidden.
  Cancelling a bolus and clearing pump alerts still work. The remotes have their own switch under
  **Watch** and **Mac**.
- **Delete history on this phone** and **Full reset**. See [Delete data and reset](../operate/erase.md).

## About & help

- **Help & documentation** opens this site.
- **Version** and **Build**, the commit the app was built from. Include them when you report a problem.
- **Software licences**: the open-source code faBolus includes and its licences.
- On a Mobi, a link to Tandem's Mobi user guide.
- **Export diagnostics**: a text file for debugging, with the pump and watch connection history, the
  pump's identity, alerts and bolus outcomes. It has no pairing code, password or glucose readings.
  Share it only with people you trust.
- **Export Dexcom Bluetooth log**, when the backup is a direct G6 or G7: what the transmitter sent since
  faBolus started. It includes glucose readings and the transmitter's identity.
- **Debug**, in a debug build only: tools for developers, such as the simulated pump.
- The regulatory statement.
