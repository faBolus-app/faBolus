# Settings

<figure class="cx2-shot phone" markdown="span">
  ![The Settings tab](../assets/screenshots/settings.png)
  <figcaption>Settings: six pages and a search</figcaption>
</figure>

Settings changes only the app. What changes the pump is on the [Pump tab](../operate/actions.md). **Search settings** finds
every setting on either tab, by its name or by one it had before.

## Alerts

Two lists: **From your pump** and **From faBolus on this iPhone**. The watch and the Mac repeat what the iPhone announces.

| Row | What's there |
| --- | --- |
| **Quiet now** | Brings notifications silently, for as long as you choose. See [Quiet mode](../operate/alerts.md#quiet-mode). |
| **Alerts on this iPhone** (on a Mobi, **faBolus's own alerts**) | Turns them off at once, except the bolus result. See [Turning all alerts off](../operate/alerts.md#turning-all-alerts-off). |
| **Low glucose**, **High glucose**, **Sensor problems**, **Pump problems & reminders** | Every alert that can warn of the same thing, each on its own row, and where it reaches you. See [Your pump's alerts](../operate/alerts.md#your-pumps-alerts). |
| **Bolus results**, **Pump connection**, **Backup CGM urgent low**, **Meal & bedtime checks**, **Other notices** | faBolus's own. See [Notifications](../operate/alerts.md#notifications). |
| **Alerts while quiet** | Which kinds still alert in quiet mode. |
| **Repeats & alarms** | On a Mobi. See [Alerts that repeat until cleared](../operate/alerts.md#alerts-that-repeat-until-acknowledged). |
| **iPhone permissions** | What iOS allows. See [Permissions](../operate/alerts.md#permissions). |
| **Still getting alerts?** | Why one can come with everything off. |

## Bolus

| Setting | Options | Default |
| --- | --- | --- |
| Where you can bolus | See [below](#where-you-can-bolus) | iPhone only |
| Opens on | Carbs or Units | Carbs |
| Unit step | 0.05, 0.1, 0.5, 1 or 2 U | 0.05 U |
| Carb step | 1, 5, 10 or 15 g | 5 g |
| Show the calculation | A breakdown under the suggested dose | On |
| Choose the corrected dose for me | Answer the calculator's correction question yes | Off |
| Tia mode | Carbs in odd numbers of grams only, rounding down or up | Off |

The steps are the same on the phone, the watch and the Mac.

**Tia mode** takes carbs only in odd numbers of grams, on the phone and every other device: a step or an entry
that lands on an even amount goes a gram down (or up, if you choose), so with a 5 g step you get 5, 9, 15, 19 g. A dose
with an even amount is refused from everywhere. Zero (a correction only) and carbs entered on the pump are unchanged.

When BG is above target the calculator asks whether to add a correction, and below it whether to reduce
the bolus. With **Choose the corrected dose for me** on, the answer is yes: the phone's bolus screen still shows
both doses with the corrected one chosen (tap the other to use it), and the watch, the Mac and the Live Activity
don't ask. If the pump's reading at Review changes the doses, the phone says so before the new dose can be
delivered. It answers only that question: a stale CGM reading or one the pump flags still adds no
correction, under 70 mg/dL the bolus is reduced as always, a dose you type yourself is sent as typed, and
every other check and the final confirmation are still asked. A watch app older than this setting keeps
asking.

### Where you can bolus {#where-you-can-bolus}

One page for every place a bolus can start: this iPhone, the Live Activity, the Apple Watch in a build that has it, the
Garmin, and each paired Mac. Each has one control, **View only** or **Can bolus**. All but the iPhone are view only until
you allow them, and faBolus asks you to confirm each time you do.

- **Largest bolus from other devices** limits a dose from the Live Activity, the watches and the Macs together, from 1 to 20 U.
  The pump's own limits always apply.
- **View only**{#safety} stops boluses, and on this iPhone pump changes too. Cancelling a bolus and clearing alerts still work.
  While this iPhone is view only, so is its Live Activity.

## Display {#display}

<figure class="cx2-shot phone" markdown="span">
  ![Display settings](../assets/screenshots/display.png)
  <figcaption>Settings → Display</figcaption>
</figure>

- **Status tiles** and **Details rows** on Home: choose which appear and in what order. Drag to reorder, swipe
  to hide, tap a hidden one to add it back. Details shows exactly the rows you choose; one your
  pump hasn't reported shows "—".
- **Statistics:** time in range, average, GMI and variability over the last day. Off by default.
- **Chart → Style:** Dots (the default) or Line. **Range:** the lowest and highest glucose drawn. Every chart (Home, the
  widgets, the Lock Screen and the watch) uses this style and range (the watch can have its own range). A reading
  above or below it is drawn at that edge, marked so it can't pass for a reading at the
  edge: a hollow ring among dots, a dotted run in a line. A line doesn't join readings more than 15
  minutes apart. The readout says each reading's own value.
- **Chart → Lines and labels:** glucose, active insulin, boluses, basal and stopped insulin, unit labels, and on a Mobi the
  pump's high and low alert levels as dashed lines (off by default).
- **Live Activity:** on the Lock Screen and in the Dynamic Island, its style, values and chart. See
  [Widgets and Live Activity](../remotes/iphone-widgets.md#live-activity).
- **Widgets:** how to add one.
- **Old readings:** see below.

Glucose is shown in mg/dL.

### Old readings {#freshness}

| Setting | Options | Default |
| --- | --- | --- |
| Glucose: mark as old after | 4, 5, 6, 8, 10, 15 or 20 min | 6 min |
| Glucose: then hide after | right away, 5 to 45 min later, or never | Never |
| Pump status (reservoir, battery, basal, Control-IQ): mark as old after | 5, 10, 15, 20, 30 or 60 min | 15 min |

A stale glucose is greyed and never fills a correction; after the hide delay it shows as "—". Stale pump
values show as "—". Age counts from when a value was measured. faBolus reads Control-IQ and the CGM sensor
session every 10 minutes, or sooner when the pump says they changed, so on the phone they're never marked
stale before 11 minutes, whatever this setting.

Two windows guard doses and can't be changed: active insulin expires after **5 minutes** and the pump's
bolus calculator settings after **15 minutes**. Every window here applies on the phone, the watch, the widgets and the
Live Activity alike.

## Connected devices

What shows or repeats what the iPhone knows. None of them talks to the pump. The [backup CGM](../setup/cgm.md), which gives the
iPhone glucose while the pump has none, is here too.

### Garmin {#watch}

<figure class="cx2-shot phone" markdown="span">
  ![Garmin settings](../assets/screenshots/watch-settings.png)
  <figcaption>Settings → Connected devices → Garmin, in a build without Garmin's SDK</figcaption>
</figure>

| Row | What's there |
| --- | --- |
| **Can it bolus?** | Opens [Where you can bolus](#where-you-can-bolus). |
| **Screens**, **Opens on** | The watch app's screens, their order, and the first one. |
| **faBolus clock** | What the [clock screen](../remotes/garmin.md#the-clock-screen) shows. Tap a place on the picture to change it. |
| **Bolus screen opens on**, **Chart**, **Details rows** | Carbs or units; the hours a tap steps through and a range of its own; the rows of its Details screen. |
| **Values for other watch faces** | Up to three besides glucose (active insulin, reservoir, pump battery, basal rate), and whether they show names such as "IOB 1.25" (off by default). |
| **Set up or change the watch** | Choose the watch in Garmin Connect, install the watch app (the build guide's [Garmin watch](../build/garmin-build.md) page), and forget the watch. |

A build without Garmin's SDK says so here. Changes reach the watch at once if it's connected, or the next time it
connects. See [Garmin watch](../remotes/garmin.md).

The watch's messages can stop reaching the phone while the phone's still reach the watch (it happened
after installing the watch app over USB, until the watch was restarted). The watch notices when the phone
doesn't answer what it always answers, holds its bolus button with "Restart watch: phone can't hear", and
says the same on the Cancel button of a bolus on its way. **Say when the phone can't hear the watch**, under
**Set up or change the watch**, turned off turns that notice and the hold off. A watch app older than this setting always shows it.

### Apple Watch

Only in a build made with the [Apple Watch app](../build/apple-watch-build.md): whether faBolus is on the watch, **Can it
bolus?**, whether it has to [**Ask for the passcode**](../remotes/apple-watch.md#bolus-from-the-watch) first (off at first),
whether it may [**Read the Dexcom sensor** and **Read Dexcom Share**](../remotes/apple-watch.md#dexcom) by itself (off at
first), and the watch app's **Screens**, **Opens on**, **Bolus screen opens on**, **Chart** and **Details rows**, set
apart from the Garmin's. See [Apple Watch](../remotes/apple-watch.md).

### Mac

Your paired Macs, up to four, each with its link's state, and **Pair another Mac**. Tap a Mac to see whether it may bolus
or to forget it. See [Mac](../remotes/mac.md).

### Hue lights

Pairing with a Philips Hue bridge, the lights faBolus may color, and what they show by day and night. See
[Hue lights](../setup/hue.md).

### Nightscout

Your own Nightscout site, and which of the pump's records faBolus sends it. Nothing comes back. See
[Nightscout](../setup/nightscout.md).

## Focus & Shortcuts {#focus}

What a Focus may do: quiet faBolus's alerts, start the bedtime check and dim the Hue lights. On a Mobi, a Focus or a
Shortcut may also start Exercise or Sleep and change the pump's sounds. Each also has to be turned on in the Focus itself:
in iOS Settings, **Focus → your Focus → Add Filter → faBolus**. iOS doesn't tell faBolus whether you have.

The page links to what can start by time too (the pump's sleep schedules and the bedtime check), to the steps for
Exercise during an Apple Watch workout, and to what [Siri](../remotes/siri-shortcuts.md) answers.

## Pump sounds & snooze {#pump-sounds}

On a pump without its own screen (a Mobi), **Pump → Alerts & sounds → Pump sounds & snooze** sets the sounds the pump itself
makes, and its snooze. A t:slim's are set on the pump.

**Snooze** sets how long three quick presses of the pump's button silence an alert or alarm that is sounding.

| Kind | Choices |
| --- | --- |
| Pump alarms, pump alerts, pump reminders, bolus, pump button bolus | Loud, medium or low beep, or vibrate, each on its own |
| CGM alerts (all of them, urgent low included) | Beep, beep repeating lows, soft beep, or vibrate |

The pump keeps one sound for each kind, not one for each alert. The medium, low and soft beeps
haven't been tested on a real Mobi: after choosing one, make sure you hear it. faBolus's own alerts on the phone
keep their sounds whatever the pump is set to.

**Change the pump’s sounds** in **Settings → Focus & Shortcuts** (off by default) lets a Focus or a Shortcut change them:

- **A Focus:** in iOS Settings, **Focus → your Focus → Add Filter → faBolus**, choose a sound for each kind you want
  changed and leave the rest at **No Change**. When the Focus ends, faBolus puts back what was there before, except
  what you changed meanwhile. If the pump is out of reach, it waits for it, and a notice tells you if they still
  aren't back after 15 minutes, as the pump may then be quieter than you expect.
- **A Shortcut:** the **Set Pump Sounds** action (see [Siri and Shortcuts](../remotes/siri-shortcuts.md#pump-sounds)).

## Help & data

- **Help & documentation** opens this site. On a Mobi there is also a link to Tandem's Mobi user guide.
- **Report a problem** offers the diagnostics file, then opens the [feedback page](../feedback.md).
- **Set up faBolus**: the few things worth setting, as shown after the first pairing.
- **Version** and **Build**, the commit the app was built from. Include them when you report a problem.
- **Software licences**: the open-source code faBolus includes and its licences.
- **Backup & restore**: a copy of faBolus's settings and the pump's, made by itself or by hand, for a new iPhone or pump.
  See [Back up and restore](../operate/backup.md).
- **Export diagnostics**: a text file for debugging, with the pump and watch connection history, the
  pump's identity, alerts and bolus outcomes, and a log of the last 14 days: Nightscout uploads, history syncs, connections,
  faBolus's own errors, and when it was open. It has no pairing code, password, site address or glucose readings.
  Share it only with people you trust.
- **Export Dexcom Bluetooth log**, when the backup is a direct G6 or G7: what the transmitter sent since
  faBolus started. It includes glucose readings and the transmitter's identity.
- **Delete data**. See [Delete data and reset](../operate/erase.md).
- **Debug**, in a debug build only: tools for developers, such as the practice pump.
- The regulatory statement.
