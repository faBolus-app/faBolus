# Actions (Mobi)

A Tandem Mobi has no screen of its own, so faBolus gives it an **Actions** tab for what you would otherwise do on a
pump's screen: stop and resume insulin, a temporary basal rate, Control-IQ's Exercise and Sleep, the sleep schedules,
and loading a cartridge. A t:slim X2 has none of this in faBolus: you do it on the pump.

!!! warning "Built against a simulated Mobi"
    The Mobi support was built and tested against a simulated pump. It hasn't been tested on a real Mobi yet. Check the pump's state after every change.

<figure class="cx2-shot phone" markdown="span">
  ![The Actions tab](../assets/screenshots/mobi-actions.png)
  <figcaption>The Actions tab on a Mobi</figcaption>
</figure>

## How changes are sent

Every change on this tab is a write to the pump, and faBolus is careful with each one:

- **One at a time.** A change waits until a read of the pump shows what it did. Until then the next one is held, and
  the screen says it is waiting.
- **Not during a bolus.** Nothing here is sent while a bolus is delivering or a dose is being prepared. **Stop
  insulin** is the exception: it is a safety stop, like a cancel, and is never held back.
- **Read-only mode** stops every change here except **Stop insulin**.
- **What you see is what the pump reported.** A value faBolus hasn't read recently is shown marked as old, and its
  controls are closed until a new read comes in.
- The [logbook](logbook.md) shows each change as the pump records it.

## Stop and resume insulin

**Stop insulin** stops all delivery, basal and bolus. While insulin is stopped, the button reads **Resume insulin**.
Both ask you to confirm. Resuming is refused without a cartridge, or before its tubing is filled.

## Temp rate

A temporary basal rate is a percent of your profile's basal for a set time.

- **Rate:** 0 to 250 %, in steps of 1. 100 % changes nothing, so **Start** stays off there.
- **Duration:** 15 minutes to 72 hours.
- **Basal over this time** lists each stretch of your profile the temp rate covers, with the rate before and after.

faBolus checks every stretch the temp rate covers, not only the first. No stretch may fall below 0.1 U/hr (Tandem's
Mobi app's floor) or go above your [basal limit](mobi-settings.md#pump-settings). If the percent you chose would do
that, faBolus moves it to the nearest percent that fits and tells you. It never turns a cut into a rise or the other
way round: when only the other side of 100 % fits, it leaves your percent and says so. 0 % (no basal at all) is
allowed, with a warning.

While a temp rate runs, the tab and the dashboard show it with its time left, and **End temporary basal** ends it.
A temp rate needs insulin running and the pump's active profile and basal limit read.

## Exercise and Sleep

The **Exercise** and **Sleep** switches start and stop Control-IQ's activities. They work only while Control-IQ is on,
a CGM session is running and the pump reports no malfunction, as in Tandem's Mobi app. After each change faBolus says
what the pump reports is now running.

They can also follow an iPhone Focus or a Shortcut: see [Focus and Shortcuts](#focus-and-shortcuts).

## Sleep schedules

Control-IQ's two sleep schedules, each on or off, with its days, start and end. They work while Control-IQ is on (no
CGM session needed). faBolus doesn't let two schedules overlap, including a Sunday night running into Monday morning.
A schedule the pump has never set gets no suggested times: **Save** waits until you pick both a start and an end.

## Load cartridge

**Load cartridge** walks through what the pump needs, step by step, following what the pump reports at each one:

1. **Change cartridge.**
2. **Fill tubing,** while you hold the pump's button.
3. **Fill cannula,** 0.1 to 1.0 U.

Each step needs insulin stopped.

When you're done, faBolus offers to resume insulin. The **Site reminder** is here too.

## Focus and Shortcuts

**Focus and Shortcuts**, at the bottom of the tab, is off at first. Turned on, it lets:

- **a Focus** start Exercise or Sleep: in iOS Settings, **Focus → your Focus → Add Filter → faBolus**. When the Focus
  ends, faBolus stops what it started. A Focus set to both starts neither;
- **faBolus's Shortcuts actions** start and stop them, for example from an Apple Watch workout automation. See
  [Siri and Shortcuts](../remotes/siri-shortcuts.md#exercise-and-sleep), and **Settings → Shortcuts & workouts** in
  faBolus for a step-by-step guide.

While an activity a Focus or a Shortcut started is running, the dashboard and the Live Activity mark it with a wand.
Every step goes in the logbook, and a failure posts a notice, including a stop still waiting for the pump 15 minutes
after the Focus ended.

## Where the logbook goes

On a Mobi with both the **Bolus** and **Actions** tabs, the tab bar has no room for the Logbook: it moves to
**Settings → History**.
