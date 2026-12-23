# Settings

<figure class="cx2-shot phone" markdown="span">
  ![The Settings tab](../assets/screenshots/settings.png)
  <figcaption>Settings, by category</figcaption>
</figure>

## Pump

The paired pump's model, name, status and API version, why the link last dropped, and the history sync.
**Pair a different pump or new code**, **Forget this pump** and **Sync history now** are here. See
[Pair your pump](../setup/pairing.md).

## Bolus & entry

| Setting | Options | Default |
| --- | --- | --- |
| Default mode | Carbs or Units | Carbs |
| Unit increment | 0.05, 0.1, 0.5, 1 or 2 U | 0.05 U |
| Carb increment | 1, 5, 10 or 15 g | 5 g |
| Show the calculation | A breakdown under the suggested dose | On |
| Auto-accept corrections | Answer the calculator's correction question yes | Off |

The increments are the steps of the bolus screen, on the phone and the watch.

When BG is above target the calculator asks whether to add a correction, and below it whether to reduce
the bolus. With **Auto-accept corrections** on, the answer is yes: the phone's bolus screen still shows
both doses with the corrected one chosen (tap the other to use it), and the watch and the Live Activity
don't ask. If the pump's reading at Confirm changes the doses, the phone says so before the new dose can be
confirmed. It answers only that question: a stale CGM reading or one the pump flags still adds no
correction, under 70 mg/dL the bolus is reduced as always, a dose you type yourself is sent as typed, and
every other check and the final confirmation are still asked. A watch app older than this setting keeps
asking.

## CGM & backup

The backup glucose source: none, Dexcom Share, Dexcom G6 or Dexcom G7. See [Backup CGM](../setup/cgm.md).

## Freshness {#freshness}

<figure class="cx2-shot phone" markdown="span">
  ![Freshness settings](../assets/screenshots/freshness.png)
  <figcaption>One set of windows for the phone, the watch, widgets and the Live Activity</figcaption>
</figure>

| Setting | Options | Default |
| --- | --- | --- |
| Glucose: mark stale after | 4, 5, 6, 8, 10, 15 or 20 min | 6 min |
| Glucose: then hide after | right away, 5 to 45 min later, or never | Never |
| Reservoir, battery, basal, Control-IQ: mark stale after | 5, 10, 15, 20, 30 or 60 min | 15 min |

A stale glucose is greyed and never fills a correction; after the hide delay it shows as "—". Stale pump
values show as "—". Age counts from when a value was measured. faBolus reads Control-IQ and the CGM sensor
session every 10 minutes, or sooner when the pump says they changed, so on the phone they're never marked
stale before 11 minutes, whatever this setting.

Two windows guard doses and can't be changed: active insulin expires after **5 minutes** and the pump's
bolus calculator settings after **15 minutes**.

## Notifications

**faBolus alerts** turns every faBolus notification and alarm off at once, except the bolus result (see
[Turning all alerts off](../operate/alerts.md#turning-all-alerts-off)). Below it, one switch per kind of
notification, all on by default, and a delay for **Pump disconnected**. The bolus result has no switch and
always comes. **Permissions** shows what iOS allows (see [Permissions](../operate/alerts.md#permissions)). For a
pump without its own screen, **Repeat until acknowledged** and **Alarm sounds** set how alerts repeat, how
often (every 2, 5, 10 or 30 minutes, 5 by default, or not at all) and what sounds an alarm (see
[Alerts that repeat until acknowledged](../operate/alerts.md#alerts-that-repeat-until-acknowledged)). See
[Alerts and notifications](../operate/alerts.md#notifications).

## Pump sounds & volume {#pump-sounds}

On a pump without its own screen (a Mobi), **Alerts & sounds → Pump sounds & volume** sets the sounds the pump itself
makes, and its snooze. A t:slim's are set on the pump.

| Kind | Choices |
| --- | --- |
| Pump alarms, pump alerts, pump reminders, bolus, quick bolus | Loud, medium or low beep, or vibrate, each on its own |
| CGM alerts (all of them, urgent low included) | Beep, beep repeating lows, soft beep, or vibrate |

The pump keeps one sound for each kind, not one for each alert. The medium, low and soft beeps aren't in Tandem's app
and haven't been tested on a real Mobi: after choosing one, make sure you hear it. faBolus's own alerts on the phone
keep their sounds whatever the pump is set to.

**Focus and Shortcuts** (off by default) lets a Focus or a Shortcut change them:

- **A Focus:** in iOS Settings, **Focus → your Focus → Add Filter → faBolus**, choose a sound for each kind you want
  changed and leave the rest at **No Change**. When the Focus ends, faBolus puts back what was there before, except
  what you changed meanwhile. If the pump is out of reach, it waits for it, and a notice tells you if they still
  aren't back after 15 minutes, as the pump may then be quieter than you expect.
- **A Shortcut:** the **Set Pump Sounds** action (see [Siri and Shortcuts](../remotes/siri-shortcuts.md#pump-sounds)).

## Display & chart {#display-chart}

- **Chart:** show glucose, the active insulin (IOB) line and bolus bars; the plot's ceiling and floor; and
  unit labels; and the **Plot style**, Dots (the default) or Line. Every plot (the chart, the widgets, the
  Live Activity and the watch) draws in this style and range (the watch can have its own range). A reading
  above the ceiling or below the floor is drawn at that edge, marked so it can't pass for a reading at the
  edge: a hollow ring among dots, a dotted run in a line. A line doesn't join readings more than 15
  minutes apart. The readout says each reading's own value.
- **Statistics card:** time in range, average, GMI and variability over the last day. Off by default.
- **Details rows** and **Dashboard pills:** choose which appear and in what order. Drag to reorder, swipe
  to hide, tap a hidden one to add it back. The Details card shows exactly the rows you choose; one your
  pump hasn't reported shows "—".

Glucose is shown in mg/dL.

## Live Activity

On or off, its style, fields and chart. See [Widgets and Live Activity](../remotes/iphone-widgets.md#live-activity).

## Watch

<figure class="cx2-shot phone" markdown="span">
  ![Watch settings](../assets/screenshots/watch-settings.png)
  <figcaption>Settings → Watch</figcaption>
</figure>

| Section | What's there |
| --- | --- |
| **Garmin** | A page of its own; see below. |
| **Pebble** | A page of its own, for a Pebble that runs faBolus's own firmware, which isn't released: pairing it with the code it shows, the link's state, **Allow bolusing from the Pebble** (off by default, and pairing again turns it off) and **Forget this Pebble**. |
| **View only** | Stops the watches, the Mac and the Live Activity from bolusing. |
| **Bolus screen** | Default mode, Carbs or Units, and the screen the watch goes to after a bolus is sent: the bolus screen, or the clock screen where it [shows the bolus](../remotes/garmin.md#the-clock-screen). The increments are the phone's. |
| **Screens and chart** | The watch's screens and their swipe order, the screen it opens on, its Details rows, what its clock screen shows around the time and glucose, and where it shows a bolus ([the clock screen](../remotes/garmin.md#the-clock-screen)), the chart ranges a tap steps through (3, 6, 12, 24 hours), and optional chart bounds of its own. |

You can use both watches at the same time. The bolus screen and the layout are the same on both. Each has a switch
to use it with faBolus. Off, the watch stays paired but gets no readings or alerts and can't bolus; what it last showed
ages and then hides, and a cancel from it still works.

On the **Garmin** page:

| Section | What's there |
| --- | --- |
| **Garmin watch** | The chosen watch and the link's state; **Choose watch in Garmin Connect**; **How to install the watch app** (opens the build guide's [Garmin watch](../build/garmin-build.md) page); **Forget watch**. A build without Garmin's SDK says so here. |
| **Bolusing** | **Allow bolusing from the watch** (off by default, and it asks you to confirm each time you turn it on); **Say when the phone can't hear the watch** (on by default; see below); **Limit remote bolus size**, from 1 to 20 U a dose, for every remote. |
| **Complications** | Up to three values besides glucose (active insulin, reservoir, pump battery, basal rate), and whether they show names such as "IOB 1.25". Names are off by default. |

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

## Safety {#safety}

**Read-only mode** makes this phone show the pump and CGM but not bolus: the Bolus tab is hidden.
Cancelling a bolus and clearing pump alerts still work. The watches and the Mac have their own switch under **Watch** and **Mac**.

## Privacy & data

**Delete history on this phone** and **Full reset**. See [Delete data and reset](../operate/erase.md).

## About & help

- **Help & documentation** opens this site.
- **Version** and **Build**, the commit the app was built from. Include them when you report a problem.
- **Export diagnostics**: a text file for debugging, with the pump and watch connection history, the
  pump's identity, alerts and bolus outcomes. It has no pairing code, password or glucose readings.
  Share it only with people you trust.
- **Export Dexcom Bluetooth log**, when the backup is a direct G6 or G7: what the transmitter sent since
  faBolus started. It includes glucose readings and the transmitter's identity.
- The regulatory statement.
