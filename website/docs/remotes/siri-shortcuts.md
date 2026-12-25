# Siri and Shortcuts

faBolus's status is in Siri and the Shortcuts app, so you can ask for it out loud or build it into your own
shortcuts and automations. The status actions only read. Two turn faBolus's quiet mode on and off
([below](#quiet)). On a pump with no screen of its own, two more
start and stop Control-IQ's Exercise and Sleep ([below](#exercise-and-sleep)), and one sets the pump's own
sounds ([below](#pump-sounds)). None of them can bolus, cancel a bolus, change any other setting or delete
anything.

The status actions read what faBolus last saved for its widgets, so they answer whether or not faBolus is running,
and they work on a locked iPhone (once it has been unlocked after a restart), as the Lock Screen widgets
do.

## Ask Siri

Say any of these without setting anything up:

| Say | Answers with |
| --- | --- |
| "What's my glucose in faBolus" | Glucose, trend and age |
| "faBolus status" | Glucose, active insulin, and anything that needs attention |
| "What's my IOB in faBolus" | Active insulin |
| "When was my last bolus in faBolus" | The last bolus and how long ago |
| "What's my time in range in faBolus" | Time in range over the last 24 hours |
| "faBolus alerts" | The alerts the app shows |
| "How much insulin is left in faBolus" | The units left in the cartridge |

## Shortcuts actions

In the Shortcuts app, search for **faBolus**. Each action gives your shortcut a value as well as its spoken
answer:

| Action | Gives |
| --- | --- |
| **Get Glucose** | A glucose reading: Current Glucose, Last Reading, Is Current, State, Trend, Beyond Sensor Range (LOW or HIGH), Measured At, Age (minutes), Source |
| **Get Glucose Readings** | The readings of the last 1 to 24 hours, each with its value and time |
| **Get Time in Range** | Over the last 1 to 24 hours: time in range, below and above (with the very low, low, high and very high bands), average, GMI, variability and the number of readings |
| **Get Active Insulin** | Units |
| **Get Insulin Remaining** | Units in the cartridge |
| **Get Pump Battery** | Percent |
| **Get Basal Rate** | Units per hour |
| **Get Control-IQ State** | Off, On, Sleep or Exercise |
| **Get Last Bolus** | Units, units asked for and delivered, its time, a bolus being delivered, whether a bolus's outcome is unconfirmed, and whether the pump is out of touch |
| **Get Alerts** | Each alert's title, message, severity, and whether it comes from the pump |
| **Is Pump Connected** | True or false |
| **Get CGM Status** | The pump's CGM state, whether a sensor session is running, when the sensor started and when it was last calibrated |
| **Get faBolus Status** | All of the above at once |

## Quiet mode {#quiet}

**Turn On Quiet** and **Turn Off Quiet** do what [**Quiet now**](../operate/alerts.md#quiet-mode) does, for any pump. Choose how
long: until you wake (the end of the pump's Sleep schedule, or the bedtime check's wake time), 1 or 4 hours, until a time, or
until you turn it off. Use them in a personal automation, such as a calendar event or arriving somewhere. They run on a
locked iPhone and don't reach the pump, which still sounds.

If a Focus turned quiet mode on, **Turn Off Quiet** doesn't end it: it lasts as long as the Focus.

## Exercise and Sleep

On a pump with no screen of its own, **Start Control-IQ Activity** and **Stop Control-IQ Activity** start
and stop Exercise or Sleep, as the switches on the Pump tab do. Use them in a shortcut, or in a personal
automation (a time of day, arriving somewhere, an Apple Watch workout starting and ending).

- Nothing runs until you turn on **Start Exercise or Sleep** in **Settings → Focus & Shortcuts** (it's off at first, and the
  same switch lets a Focus start and stop them). While it is off, an action sends nothing and says so.
- Each sends only when the Actions switch could be used: the pump connected, Control-IQ on, a CGM session
  running, no malfunction, and the phone not read-only. It sends once, or not at all, and keeps nothing to
  send later.
- It gives True when the pump then reports the activity as asked, says what happened, and puts it in the
  logbook. Only a run that didn't do what it asked posts a notice; turn that off under Notifications,
  **Focus and Shortcut problems**.
- Both run on a locked iPhone, so a workout automation works with the phone in a pocket. Neither has a Siri
  phrase: only a shortcut or automation you made runs them.
- While an activity a Shortcut or a Focus started runs, Home and the Live Activity mark it
  with the activity's symbol and a wand.
- What a Shortcut starts is yours, as a tap is: a Focus ending later doesn't stop it. Whatever acts last (a
  Focus, a Shortcut, a sleep schedule or the switch) is what the pump runs.

To run Exercise during a workout, see **Settings → Focus & Shortcuts → Start Exercise with a workout** in faBolus: it walks through an
Apple Watch Workout automation in the Shortcuts app. faBolus can't make the automation for you.

## Controls {#controls}

faBolus has three controls for **Control Center**, the **Lock Screen** and the **Action button**. Add them as you would any
app's. An Apple Watch with watchOS 26 or later can offer them too, and runs them on the iPhone.

| Control | Does |
| --- | --- |
| **Quiet** | Turns [quiet mode](#quiet) on until you wake, or off |
| **Exercise**, **Sleep** | Starts and stops it on a pump with no screen of its own, by the same rules as the [Shortcuts actions](#exercise-and-sleep), **Start Exercise or Sleep** included |

They work on a locked iPhone, so anyone holding it could tap one you put on the Lock Screen. Exercise and Sleep say **Not
known** once the pump hasn't reported for a while. iOS draws them again only when faBolus tells it to, so if faBolus isn't
running a control can still show what was true earlier: open faBolus to be sure.

## Pump sounds {#pump-sounds}

On a pump with no screen of its own, **Set Pump Sounds** sets how the pump sounds for each kind of alert: pump
alarms, pump alerts, CGM alerts, reminders, bolus and the pump button's bolus. Choose a loud, medium or low beep, or vibrate
(CGM alerts have their own choices), and leave a kind at **No Change** to keep the pump's.

- It works once you turn on **Change the pump's sounds** in **Settings → Focus & Shortcuts**. That
  switch is apart from the one for Exercise and Sleep.
- It sends once, or not at all: the pump connected, no bolus going, and the phone not read-only. It gives True when
  the pump then reports the sounds, and puts each run in the logbook. A run that didn't set them posts a notice.
- The sounds stay until something changes them. To have them only for a while, use a Focus with faBolus's filter
  instead (see [Pump sounds & snooze](../customize/settings.md#pump-sounds)).

## Old values are never given as current

Each value is judged when you ask, on the same [freshness windows](../customize/settings.md#freshness) as
the app, from the time it was measured:

- A glucose past the glucose window is said to be stale, with its age ("No current glucose. The last
  reading, 124 mg/dL, is stale: it was taken 25 minutes ago."). **Current Glucose** is then empty; the
  number is in **Last Reading**, with **Is Current** off. If you set the app to hide old readings, a reading
  past that is given without its number.
- A sensor LOW or HIGH is said as LOW or HIGH. Its number is the sensor's limit, marked in **Beyond Sensor
  Range**.
- Active insulin, the cartridge, the battery, basal and Control-IQ come back empty once they're past their
  window, and the spoken answer says what they were and when.
- The last bolus is history, so it's given whatever its age, with its time. It's the newest of the pump's
  history and the pump's report after a bolus from faBolus, so a bolus given on the pump's own screen counts
  once faBolus has synced the pump's history (about a minute). While the pump isn't connected,
  the answer adds that a bolus given on the pump since may be missing.
- If faBolus hasn't updated for about 10 minutes (it was closed, or iOS stopped it), the answer says when it
  last did, and **Is Pump Connected** is false. Open faBolus to bring it up to date. When iOS starts faBolus
  to answer, the answer waits up to 8 seconds for faBolus to reach the pump; if it can't, you get the last
  values, judged by their age.

None of this reads the pump any more often. The actions read what faBolus saved; waiting re-reads that, not
the pump.

In a shortcut, check **Is Current** (or whether **Current Glucose** has a value) before you act on a glucose.

## Not included

- Anything else that changes something: boluses, cancelling, clearing pump alerts, the pump's other
  settings, faBolus's settings. faBolus doses only through its own screens, the Live Activity and the watch.
- The bolus calculator's settings (carb ratio, correction factor, target): they're dose inputs, left to
  the calculator, which checks their age itself.
- History older than the day faBolus keeps, and the logbook.
