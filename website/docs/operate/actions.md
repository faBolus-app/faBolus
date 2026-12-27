# The Pump tab

Everything that changes the pump is on the **Pump** tab. At its top are the pump, its link, and how much insulin and
battery it has left.

A Tandem Mobi has no screen of its own, so here you do what you would otherwise do on a pump's screen: stop and resume
insulin, a temporary basal rate, Control-IQ's Exercise and Sleep, the sleep schedules, changing the cartridge, and the
pump's own settings ([Managing a Mobi](mobi-settings.md)). While it's out of reach the rows are greyed out.

On a t:slim X2 the tab shows the active profile, Control-IQ and the max bolus. You change them on the pump.

Both have the [backup CGM](../setup/cgm.md) and **Pump details**: its name, pairing, history sync and API version.

!!! warning "Partly tested on a real Mobi"
    The Mobi support was built mostly against a simulated pump and has been only partly tested on a real Mobi.
    Check the pump's state after every change.

<figure class="cx2-shot phone" markdown="span">
  ![The Pump tab](../assets/screenshots/mobi-actions.png)
  <figcaption>The Pump tab on a Mobi</figcaption>
</figure>

## How changes are sent

Every change on this tab is a write to the pump, and faBolus is careful with each one:

- **One at a time.** A change waits until a read of the pump shows what it did. Until then the next one is held, and
  the screen says it is waiting.
- **Not during a bolus.** Nothing here is sent while a bolus is delivering or a dose is being prepared. **Stop
  insulin** is the exception: it is a safety stop, like a cancel, and is never held back.
- **View only** stops every change here except **Stop insulin**.
- **What you see is what the pump reported.** A value faBolus hasn't read recently is shown marked as old, and its
  controls are closed until a new read comes in.
- [History](logbook.md) shows each change as the pump records it.

## Stop and resume insulin

**Stop insulin** stops all delivery, basal and bolus. While insulin is stopped, Home and the Bolus tab say so too, and the
button here reads **Resume insulin**. Both ask you to confirm. Resuming is refused without a cartridge, or before its
tubing is filled, with a row that opens the step it needs.

faBolus holds a bolus while insulin is stopped: see [Bolus and cancel](bolus.md#while-insulin-is-stopped).

## Temp rate

A temporary basal rate is a percent of your profile's basal for a set time.

- **Rate:** 0 to 250 %. Type it, or step by 5. 100 % changes nothing, so **Start** stays off there.
- **Duration:** 15 minutes to 72 hours.
- **Basal over this time** lists each stretch of your profile the temp rate covers, with the rate before and after.

faBolus checks every stretch the temp rate covers, not only the first. No stretch may fall below 0.1 U/hr
or go above your [basal limit](mobi-settings.md#pump-settings). If the percent you chose would do
that, faBolus moves it to the nearest percent that fits and tells you. It never turns a cut into a rise or the other
way round: when only the other side of 100 % fits, it leaves your percent and says so. 0 % (no basal at all) is
allowed, with a warning.

While a temp rate runs, the tab and Home show it with its time left, and **End temp rate** ends it.
A temp rate needs insulin running and the pump's active profile and basal limit read.

## Exercise and Sleep

The **Exercise** and **Sleep** switches start and stop Control-IQ's activities. They work only while Control-IQ is on,
a CGM session is running and the pump reports no malfunction. After each change faBolus says
what the pump reports is now running.

They can also follow an iPhone Focus or a Shortcut: see [Focus & Shortcuts](#focus-and-shortcuts).

## Sleep schedules

Control-IQ's two sleep schedules, each on or off, with its days, start and end. They work while Control-IQ is on (no
CGM session needed). faBolus doesn't let two schedules overlap, including a Sunday night running into Monday morning.
A schedule the pump has never set gets no suggested times: **Save** waits until you pick both a start and an end.

## Change cartridge {#load-cartridge}

**Change cartridge** goes through the whole change in five steps, following what the pump reports at each one:

1. **Stop insulin.**
2. **Change the cartridge,** with the infusion set off your body.
3. **Fill the tubing,** still with the set off, while you hold the pump's button.
4. **Fill the cannula,** 0.1 to 1.0 U, with the new infusion set on. Skip it for a steel needle set, which has no cannula.
5. **Resume insulin.** Until then insulin is still stopped.

The steps that need your hands have a short drawing that moves, or stands still with Reduce Motion on. It shows what to
do, never what your pump is doing.

**One step only** has the middle three on their own; each needs insulin stopped. If you leave part way, the pump stays where
it is with insulin stopped. Opening the page again carries on from there, or, if you left between two parts, faBolus tells
you which one to choose. Leaving the page with insulin stopped asks
whether to resume it.

If a step doesn't go, faBolus says why under it. If the connection drops while the pump is filling, let go of its button and
keep the set off: once the pump is back, faBolus checks how far it got before it offers the next step.

The **Site reminder** is here too.

## Focus & Shortcuts {#focus-and-shortcuts}

**Start Exercise or Sleep** in [Settings → Focus & Shortcuts](../customize/settings.md#focus) is off at first. Turned on,
it lets:

- **a Focus** start Exercise or Sleep: in iOS Settings, **Focus → your Focus → Add Filter → faBolus**. When the Focus
  ends, faBolus stops what it started. A Focus set to both starts neither;
- **faBolus's Shortcuts actions** start and stop them, for example from an Apple Watch workout automation. See
  [Siri and Shortcuts](../remotes/siri-shortcuts.md#exercise-and-sleep); the same page in Settings has the steps;
- **faBolus's controls** start and stop them from Control Center, the Lock Screen, the Action button or an Apple Watch, on a
  locked phone too. See [Controls](../remotes/siri-shortcuts.md#controls).

While an activity a Focus or a Shortcut started is running, Home and the Live Activity mark it with a wand.
Every step goes in History, and a failure posts a notice, including a stop still waiting for the pump 15 minutes
after the Focus ended.
