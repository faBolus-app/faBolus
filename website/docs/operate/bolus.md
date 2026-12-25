# Bolus and cancel

!!! warning "Check every dose"
    faBolus is experimental and not FDA-cleared. Check the dose before you press Deliver.

<figure class="cx2-shot phone" markdown="span">
  ![The bolus screen](../assets/screenshots/bolus.png)
  <figcaption>Carbs, glucose, the suggested dose, and Review</figcaption>
</figure>

## Give a bolus

<ol class="cx2-steps">
<li>Open the <strong>Bolus</strong> tab. It opens in <strong>Carbs</strong> or <strong>Units</strong>, as set in <strong>Settings → Bolus</strong>.</li>
<li><strong>Carbs:</strong> enter the grams. <strong>Blood glucose</strong> shows the current CGM reading; leave it to correct from that reading, or type a fingerstick value in mg/dL. The <strong>Suggested dose</strong> comes from your pump's carb ratio, correction factor, target and active insulin, and the dose below follows it until you change it.<br><strong>Units:</strong> enter the dose.</li>
<li>Tap <strong>Review</strong>.</li>
<li>Check the sheet that opens and tap <strong>Deliver</strong>.</li>
</ol>

The steppers move by your unit and carb steps. **Show the calculation** breaks the suggestion into
carbs, correction and active insulin. With [Tia mode](../customize/settings.md#bolus) on, carbs are odd numbers of
grams.

On a Mobi, the review also offers an **extended bolus**: see [Bolus on a Mobi](mobi-settings.md#bolus-on-a-mobi).

## What happens at Review {#what-happens-at-confirm}

faBolus reads the pump's bolus settings and active insulin again, then:

- **If a value changed the dose**, it says so and asks whether to use the new dose or keep yours.
- **If the CGM reading is old or missing**, it asks whether to include it or bolus for carbs only. An old
  reading is never used without asking.
- **If the pump's settings couldn't be read fresh**, it asks before using the last ones it has.
- **If a bolus can't be given now**, it says why: for example the pump isn't connected, another bolus is
  running, or an earlier bolus's outcome is unknown.

The last sheet shows the dose, what it's for (carbs, the glucose it corrects from, active insulin), and
any notices above **Deliver**, most important first. For example: the cartridge state wasn't read, or
the dose differs from what the calculator suggests. Nothing is sent until you tap **Deliver**.

The pump's own limits apply: its minimum bolus and the maximum bolus set on the pump (on a Mobi, 25 U at most).

## While insulin is stopped

While the pump reports insulin stopped, faBolus holds a bolus from everywhere: the phone, the Lock Screen, the watch and
the Mac. The Bolus tab says so at the top. Resume insulin first, on a Mobi from the [Pump tab](actions.md) and on a
t:slim on the pump. A Mobi is asked once more just before a bolus is sent. Basal-IQ pausing basal doesn't hold a bolus.

## While it delivers

Home and the Bolus tab show the bolus delivering, then its result: delivered, stopped (with how much went in),
refused by the pump, or not delivered. A notification also tells you the result.

## Cancel {#cancel}

While a bolus delivers, tap **Cancel bolus** on Home or the Bolus tab. faBolus tells you what happened:

- **Bolus cancelled**;
- **Stopped before anything was delivered**;
- the pump didn't cancel, so the bolus may have finished: check the pump;
- the pump isn't connected or the cancel wasn't confirmed: cancel on the pump (a Mobi has no screen, so keep trying
  from faBolus, or stop insulin from the [Pump tab](actions.md)).

A cancel is never refused, by view only or anything else. It goes ahead of everything waiting to be
sent except a bolus request already queued, which it follows, and it waits for the one request already on
its way to the pump to be answered (up to 60 s if the pump doesn't answer); meanwhile you can stop the
bolus on the pump. A bolus that ends with less than asked
shows as **stopped**, with the amount the pump reports.

## If the outcome is unknown

If the link drops after a bolus starts, faBolus may not know how much went in. It notifies you at once
and shows a banner, and no new bolus can start, even after a restart, until either:

- the pump's history settles it (faBolus searches it on its own when the pump reconnects), or
- you check the pump's history and tap **I checked the pump**, then **Yes, I checked the pump**. The
  outcome stays unknown in the app until the history settles it, but you can bolus again.

A Mobi has no screen to check, so there faBolus settles it from the pump's own records, and otherwise asks you to
compare it with a fresh read of the pump before you clear it: see
[Bolus on a Mobi](mobi-settings.md#bolus-on-a-mobi).

## Carbs recorded on the pump

A carb bolus also sends the carbs, and the glucose it corrects from, to the pump with the bolus, so the pump records them with the bolus.

## From the watch

The watch, a Mac and the Live Activity can ask for a bolus too, once you allow it. See
[Garmin watch](../remotes/garmin.md), [Apple Watch](../remotes/apple-watch.md), [Mac](../remotes/mac.md) and
[Widgets and Live Activity](../remotes/iphone-widgets.md#bolusing-from-the-live-activity).
