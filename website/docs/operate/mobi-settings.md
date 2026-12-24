# Managing a Mobi

A t:slim X2 has its own screen, and its settings are changed there. A Tandem Mobi has none, so faBolus is its display,
and changes its settings from the phone. This page covers the pump's own settings, its CGM, its
alerts and alarms, and what is different about a bolus. The [Actions tab](actions.md) covers stopping insulin, temp
rates, Exercise and Sleep, sleep schedules and loading a cartridge.

!!! warning "Partly tested on a real Mobi"
    The Mobi support was built mostly against a simulated pump and has been only partly tested on a real Mobi.
    After you change a setting, check that the pump reports what you set.

Changes to these settings go to the pump as the [Actions tab's](actions.md#how-changes-are-sent) do: one at a time,
never while a bolus is delivering, and not in read-only mode. Each screen shows the values the pump last reported, and
**Save** stays off until you change something.

<figure class="cx2-shot phone" markdown="span">
  ![Pump settings on a Mobi](../assets/screenshots/mobi-pump-settings.png)
  <figcaption>The pump settings, under Settings → Pump</figcaption>
</figure>

## Settings → Pump

### Pump settings

| Row | What you can do |
| --- | --- |
| **Personal profiles** | See [Personal profiles](#personal-profiles). |
| **Control-IQ** | Turn Control-IQ on or off, and, while it's on, set the **weight** (20 to 440 lb) and **total daily insulin** (5 to 200 U) it works from, both in whole numbers. The pump takes weight in pounds; kilograms are shown as a guide. |
| **Quick bolus** | Turn the pump button's quick bolus on or off, and set what each press adds: a step in units, or in grams of carbs, which the pump turns into insulin with the active profile's carb ratio. |
| **Delivery limits** | **Max bolus**, the largest single bolus the pump gives: 1 to 25 U, in whole units. **Basal limit**, the highest basal rate the pump runs while Control-IQ is off: 0.2 to 15 U/hr, and never below your profiles' highest basal rate. |
| **Sleep schedules** | The same as on the [Actions tab](actions.md#sleep-schedules). |
| **Pump time & date** | The pump's clock. faBolus keeps it on the phone's local time, including time zone changes: see [The pump's clock](#the-pumps-clock). |
| **Pump info** | The pump's serial, part and model numbers, the software on each of its processors, and its API version. A link to Tandem's Mobi user guide is in **Settings → About & help**. |

### Beep the pump

**Beep the pump** makes the pump beep and vibrate so you can find it. It's locked for 10 seconds after each press.

### Unpair this pump

**Unpair this pump** first tells the Mobi to forget the phone, then forgets the pump in faBolus. Before anything is
sent, faBolus warns that pairing the Mobi again, to faBolus or to another app, needs its charging pad: that's the
only way into pairing mode. The same warning comes before a full reset, or before pairing a different pump in the
Mobi's place.

While a bolus is delivering, or its outcome is unknown, faBolus refuses to unpair a Mobi it can reach, since only
faBolus can stop or settle that bolus. If the pump can't be reached, faBolus warns you and lets you decide.

### The pump's clock

faBolus sets the Mobi's clock when it is a minute or more off the phone's local time. It never does so while a bolus
is delivering or a bolus's outcome is unknown, and only once it has read the pump's whole history, so no record is
redated. Each change posts a notice saying how far the clock moved (turn it off under **Notifications → Pump clock
set**) and goes in the logbook. Read-only mode stops it.

## Personal profiles

**Settings → Pump → Personal profiles** lists the pump's profiles, with the active one marked. faBolus reads every
profile in full before it offers a change, and checks each change against that read.

- **New profile** creates one; it reaches the pump with its first time segment, from midnight. The pump holds six
  profiles at most.
- **Options** on a profile's screen: **Make active**, **Rename**, **Make a copy** and **Delete**. A name is up to 16
  letters, digits and spaces.
- **Time segments:** each has a start time, a basal rate, a carb ratio, a correction factor and a target glucose.
  Add, change or delete one. **Basal per day** adds up the profile's basal.
- **Bolus settings:** the insulin duration, and whether the profile takes carbs.

Changing the active profile's basal changes delivery at once, and so does activating another profile. Neither is sent
while a bolus is delivering.

## CGM

On a Mobi, **Settings → CGM** has a **Pump CGM** section for the Dexcom sensor the pump reads. A
t:slim's sensor is managed on the pump.

- **G6:** enter the transmitter ID (twice), then **Start Sensor**, with or without the sensor code.
- **G7:** pair a sensor with its 4-digit code (entered twice). **Rejoin G7** pairs the last G7 again without typing
  its code, while the pump still holds it.
- **Stop the sensor**, after two questions.
- **Calibrate CGM** sends a fingerstick to the sensor. It needs a sensor session that has finished warming up. After
  a calibration, faBolus may offer to bolus from that fingerstick. In the bolus screen it counts only as long as a
  CGM reading would, then it's cleared.
- **CGM details** and **CGM history**.
- **Change sensor type**, while no sensor session is running.

The [backup CGM](../setup/cgm.md) is below, as on a t:slim.

## Alerts and sounds on the pump

**Settings → Alerts & sounds** has a **Pump** section on a Mobi. These are saved on the pump itself, apart from
faBolus's own notifications on the phone.

| Screen | What's there |
| --- | --- |
| **Pump alerts & reminders** | The **low insulin alert** level, **Auto-Off** (the pump alerts when nothing has been done with it for the time you set, and stops insulin if no one answers), and the reminders: low and high glucose checks, a glucose check after a bolus, meal bolus reminders and the site reminder. |
| **Pump sounds & volume** | How the pump sounds for each kind of alert, and its snooze. See [Pump sounds & volume](../customize/settings.md#pump-sounds). |
| **CGM alerts** | The pump's high and low glucose alerts (the low one with a repeat), rising fast, falling fast, and no sensor readings. |

faBolus has no high, low, rate or no-readings alert of its own: turn one off here and neither the pump nor the phone
alerts you for it. **Settings → Display → Show the pump's CGM alert levels** draws the high and low levels on the
glucose chart (off by default).

## Alarms and alerts

A Mobi can't show its alerts on a screen of its own, so the phone does more than it does for a t:slim:

- **Alarms repeat until you acknowledge them,** and the most serious sound through silent mode. See
  [Alerts that repeat until acknowledged](alerts.md#alerts-that-repeat-until-acknowledged).
- **A pump alarm comes up full screen** while faBolus is open. **Acknowledge** stops faBolus repeating it and asks the
  pump, once, to clear it. If the pump still reports it, it stays in the **Alerts** tab, which says the pump hasn't
  cleared it.
- **A malfunction comes up full screen** with the part that failed, its code and the number to call. Closing it
  sends the pump its acknowledgement; the **Alerts** tab shows whether the pump took it, and offers it again until it
  has.
- **Dismissing an alert** on the phone or the watch sends the pump its acknowledgement, and the alert shows as cleared
  once the pump's next read no longer lists it.
- **Opening faBolus** tells the pump you're there, which clears an Auto-Off alert once the pump takes it.

## Bolus on a Mobi

A bolus works as on a t:slim ([Bolus and cancel](bolus.md)), with these differences:

- **Extended bolus.** At review you can extend the food insulin: a share now (0 to 90 %), the rest over 15 minutes to
  8 hours (up to 2 hours with Control-IQ on). It's reviewed again before it goes. During its later part you can still
  give a bolus all now, and the dashboard then shows a **Cancel** for each, naming the bolus it stops. A second
  extended bolus waits until the first ends.
- **The CGM reading is checked another way.** Before it corrects a dose, faBolus reads the Mobi's calculator values
  again: the reading has to be there, and the pump has to say it may fill in a correction. Otherwise the correction is
  left out until you type a fingerstick BG.
- **A bolus whose outcome is unknown** is settled from the pump's own records, at once and on every reconnect. What
  they can't settle stays blocked until you open **Unknown bolus**, compare it with the pump's last bolus and active
  insulin read just then, and tap **Clear and allow bolusing**. The outcome stays unknown until the pump's records
  settle it.
- **A bolus is 25 U at most,** or the pump's own max bolus if that's lower.
- **To cancel**, use faBolus: a Mobi has no screen to cancel on.

The watch, the Mac and the Live Activity bolus a Mobi too. The watch and the Mac also offer the extended bolus and the
unknown-outcome review.
