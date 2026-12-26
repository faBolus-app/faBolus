# Garmin watch

The faBolus watch app runs on a **Garmin Venu 3S**. It shows what the phone sends it and can ask the
phone to bolus, cancel or clear an alert. It never talks to the pump: the phone checks every request and
sends the bolus. To install it, see [Garmin watch (build)](../build/garmin-build.md).

## The screens

Swipe up and down to move between them. Choose which appear, their order and the one the app opens on in
**Settings → Connected devices → Garmin** on the phone.

| Screen | Shows |
| --- | --- |
| **Glance** | Glucose with its trend and age, and the bolus button |
| **Glucose only** | Glucose, without a bolus button |
| **Clock + glucose** | The time and glucose, and what you choose around them, without a bolus button |
| **Bolus button only** | Just the bolus button |
| **Alerts** | The pump's open alerts |
| **History plot** | Recent glucose; tap to step through the chart ranges you chose |
| **Details** | Rows you choose, such as active insulin, reservoir, battery, open alerts and the app version |

### The clock screen

The clock screen has eight places around the time and glucose: a line above the time and one at the bottom, a
circle on each side of the glucose, and four smaller circles in the corners. Choose what each shows, or nothing, in
**Settings → Connected devices → Garmin → faBolus clock** on the phone, by tapping it on the picture. Only the date shows until you choose. The time
and glucose keep their size whatever you add.

The time can be **digital** or **analog**. The analog face has five styles of hands (Sword, Baton, Dauphine, Leaf,
Slim), five dials (Marks, Numbers, Track, Diver, Minimal) or No tick marks, a second hand or none, and the
glucose as a number or as its own small dial, with a marker on the chart's scale. Every place is a circle on it, and the
date at the top can instead be one line of larger text, such as MON 23. With No tick marks the values and the
glucose sit further out, with more room between them, and the glucose lower still while the bottom
place is empty and no bolus shows there. The hands are solid and pass over the
glucose and the places, so one can hide a value, or a digit of it, for a while. The watch's other screens always show
them.

- **From the phone:** reservoir, pump battery, active insulin, basal, Control-IQ, the last bolus or the time since it,
  the time since an auto-correction, sensor age and time left, last calibration, carb ratio, correction factor,
  target, open alerts, and the phone and pump link.
- **From the watch:** its battery, heart rate, steps, floors, active minutes, distance, calories, stress, breathing,
  notifications, temperature, date and seconds.

Each shows as an icon, a value, or both, with or without its circle. The reservoir, the batteries and others
whose picture says enough can also show as a larger icon alone. The circle fills with what's left of the
reservoir, a battery or the sensor, and with your goal for steps, floors and active minutes. It turns yellow
when the pump says the reservoir is low, and red when it's empty or a battery is at 20% or less. The pictures
of the reservoir and the batteries fill and drain too, and a bolt in the battery means it is charging.

faBolus knows the size of a Mobi's cartridge. It doesn't know a t:slim's, so the reservoir's circle fills only once
you choose the amount it is full at.

A value older than the phone's window for it shows as `--`, with a dashed circle in place of a level.

**Running bolus** is one of the choices of every place, on top of what the place shows; one place has it at a time. While one is delivering, a drop fills there in place of what
that place usually shows, whether the bolus came from the watch, the phone or the pump. For 3 minutes after one you
sent from the watch, a mark says how it ended: a green check once the pump reports it delivered, or a yellow square if
it was stopped or not delivered. A yellow exclamation mark means the outcome isn't known yet. Tap the drop to open the
bolus screen, where Cancel is.

After you send a bolus, the watch goes back to the bolus screen. To go to the clock screen instead, turn on **Go to
it after sending a bolus** on the faBolus clock page, which also adds the clock to the watch's screens and gives the
bolus a place if it has none. A refusal, a question or an unknown outcome still brings
up its own screen.

The watch also has a glance in Garmin's glance list, and complications for watch faces that show them:
glucose, and up to three values you choose on the phone. A complication can't show a value's age, so an
old value shows as `--`, never as a number that could pass for current. Arrows are drawn with plain characters (`^ / -> \ v`) so every face's
font can show them.

## Bolus from the watch

The watch is **View only** until you set **Garmin** to **Can bolus** in
**Settings → Bolus → Where you can bolus** on the phone. The phone asks you to confirm each time you allow it.

<ol class="cx2-steps">
<li>Tap the bolus button. The screen opens in <strong>Carbs</strong> or <strong>Units</strong>, as set on the phone, and steps by the phone's steps.</li>
<li>Set the carbs or the units. In carbs, the watch shows the dose it works out from the pump's settings as you go.</li>
<li>If the CGM reading is old, the watch asks: <strong>Include reading</strong> or <strong>Carbs only</strong>.</li>
<li>Tap <strong>Deliver</strong>, then tap <strong>1 → 2 → 3</strong> in order. A wrong tap starts over.</li>
</ol>

The phone then checks the request and delivers it, or refuses it and says why. Once the request reaches
the phone, the watch goes back to the bolus screen. The line over the bolus button says what the bolus is
doing, with its dose (**Sending 2.00 U**, **Starting 2.00 U**, **Delivering 2.00 U**), and the reading's
age moves above the glucose number meanwhile. The button is **Cancel** until the bolus ends, then
**Bolus** again; the line says how it ended (**Delivered 2.00 U**, **Stopped · 0.40 U delivered**) for a
minute. If the phone refuses the request, asks you to confirm something, or the watch can't tell what
happened (**Outcome unknown**, **No answer**), the request's screen comes back with a buzz, with the
reason and, for a question, **Go on**.

What the phone checks:

- the request is less than 2 minutes old by the phone's clock, and is acted on at most once, even if the
  watch sends it again;
- for carbs, the phone works the dose out again from the pump's latest values, and refuses it as
  **Dose changed** if it differs from the watch's by more than 0.10 U;
- your remote bolus size limit, if you set one, and the pump's own limits;
- everything the phone's own bolus checks, such as no unknown outcome waiting.

While a bolus delivers, the watch offers **Cancel**. A cancel is never refused. If the pump hasn't
stopped the bolus 5 seconds after Cancel, the button says **Not stopped yet. Use the pump**.

If the phone isn't reachable, the watch says **Phone not connected. Nothing was sent.** If the phone
doesn't answer after a request went out, it says **No answer from the phone. Check the pump before dosing
again.**

### With a Mobi

- The watch also offers an **extended bolus**, and shows how it splits for a second look before it goes. During its
  later part you can send another bolus. **Cancel** then stops that bolus first, and the later part next.
- A bolus whose outcome is unknown can be reviewed on the watch, beside the pump's last bolus and active insulin read
  just then, and cleared there.
- Where the watch would send you to the pump's screen for a t:slim, it sends you to faBolus on the phone for a Mobi.

## Alerts on the watch

The watch mirrors the pump alerts the phone shows: the phone is the authority, and the watch shows what
it sends. An alert appears as a card. The watch offers **Clear** only once your pump has accepted a clear
from the phone (see [Alerts](../operate/alerts.md#clearing-an-alert-from-the-phone)); otherwise the card
says to clear it on the pump. For a Mobi, clearing an alert sends the pump its acknowledgement, and an alert that
repeats on the phone can be acknowledged from the watch.

## The phone has to be nearby

The watch reaches the phone through Garmin Connect over Bluetooth, and the phone reaches the pump. If the
phone is out of range, the watch keeps showing the last values with their age, and greys or hides them
as they get old.

## When the versions don't match

The phone and watch apps speak one version of their message format. If they don't match, the watch says
**Update faBolus on phone** or **Update the watch app**, and offers no bolus.
