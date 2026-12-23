# Pair your pump

faBolus pairs with your pump once, using its pairing code. After that it reconnects on its own. A t:slim X2
shows its code; a Mobi has its code inside the cartridge area ([Pair a Mobi](#pair-a-mobi)).

!!! warning "One controller at a time"
    The pump pairs with one app at a time. Unpair Tandem's own app (t:connect for a t:slim, the Mobi app for a
    Mobi) before you pair faBolus. On a t:slim each switch needs a new code from the pump; a Mobi needs its
    charging pad.

## Pair a t:slim X2

<ol class="cx2-steps">
<li>Keep the pump next to the phone.</li>
<li>On the pump, go to <strong>Options → Device Settings → Bluetooth Settings</strong>. Turn <strong>Mobile Connection</strong> on if it's off, then tap <strong>Pair Device</strong>. The pump shows a pairing code.</li>
<li>In faBolus, tap <strong>Connect a pump</strong> (on the first screen, the dashboard, or <strong>Settings → Pump</strong>). faBolus looks for pumps in pairing mode, and yours appears in the list, the nearest first. A pump that isn't close to the phone isn't listed. Select yours if it isn't already.</li>
<li>Type the code and tap <strong>Pair</strong>.</li>
</ol>

The code is one of two kinds, and faBolus handles both:

- **6 digits** on most pumps;
- **16 letters and numbers** on older firmware (before v7.7). Type it exactly as shown; it's
  case-sensitive.

<div class="cx2-check" markdown>
**Success looks like:** the sheet closes, **Settings → Pump** shows **Connected**, and the dashboard
fills in with glucose, active insulin, reservoir and battery within a few seconds.
</div>

If the pump doesn't show up, the sheet offers **Search again** after a while.

## Pair a Mobi

A Mobi has no screen, so faBolus walks you through it, as Tandem's Mobi app does:

<ol class="cx2-steps">
<li>Unpair the Mobi from any other app, such as Tandem's Mobi app, and close that app: a Mobi takes one app at a time.</li>
<li>Put the pump on its charging pad. In faBolus, tap <strong>Connect a pump</strong>; the Mobi appears in the list.</li>
<li>Pick up the pump and press its button twice.</li>
<li>Enter the 6-digit pairing code from inside the pump's cartridge area and tap <strong>Pair</strong>. faBolus can save the code on this iPhone, since a Mobi's code doesn't change.</li>
</ol>

If the Mobi doesn't show up, forget it in the iPhone's **Settings → Bluetooth** (tap ⓘ beside it, then
**Forget This Device**), put it back on its charging pad and search again. faBolus takes a Mobi at firmware
API 3.8 up to below 4.0, as Tandem's Mobi app does, and says so if yours is outside that.

## After pairing

- The pairing stays on the phone. faBolus reconnects by itself when the pump comes back in range, also in
  the background, and after you install a new build.
- **Settings → Pump** shows the pump's model, name, status and API version, and why the link last
  dropped. On a Mobi it also has the pump's own settings: see [Managing a Mobi](../operate/mobi-settings.md).
- **Pair a different pump or new code** pairs again. If you cancel, the pump you had reconnects.
- **Forget this pump** disconnects and removes the pairing and the logbook. To use the pump again you
  pair with a new code. On a Mobi it's **Unpair this pump**: faBolus first tells the pump to forget the phone, and warns
  that pairing the Mobi again needs its charging pad.

## Pump history

While connected, faBolus checks the pump for new history every minute, and after each bolus, basal change, BG entry and
CGM reading. It keeps the history on the phone, in the [logbook](../operate/logbook.md). **Settings → Pump → Sync
history now** reads it at once.

## faBolus and t:connect

faBolus doesn't do everything Tandem's apps do; for example, it doesn't upload your pump's data to Tandem's
t:connect web app. To use Tandem's app for a while, pair it, then pair faBolus again (a t:slim shows a new code; a
Mobi goes back on its charging pad).

!!! tip "Nothing connects?"
    Check that the pump is in pairing mode, that faBolus may use Bluetooth (iPhone **Settings → faBolus**),
    and that t:connect isn't connected to the pump. More in [Troubleshooting](../troubleshoot.md).
