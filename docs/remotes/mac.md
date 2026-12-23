# Mac

faBolus for Mac is a menu bar app. It shows what the iPhone sends it, boluses if you allow it, stops a
bolus and answers alerts. It never talks to the pump: like the watch, it asks the phone.

## Install it

You need macOS 15 or later, and the project already set up for your iPhone
([Put it on your iPhone](../build/build-app.md)).

<ol class="cx2-steps">
<li>In Xcode, open <strong>faBolus.xcodeproj</strong> and choose the <strong>faBolusMac</strong> scheme, with <strong>My Mac</strong> beside it.</li>
<li>Press <strong>Run</strong>. faBolus appears in the menu bar; it has no Dock icon.</li>
<li>To keep it, choose <strong>Product → Show Build Folder in Finder</strong> and copy <strong>faBolus</strong> from <strong>Products/Debug</strong> to your Applications folder. Open it from there and turn on <strong>Open at login</strong> in its settings.</li>
</ol>

## Pair your iPhone

<ol class="cx2-steps">
<li>On the Mac, click the menu bar item, then <strong>Pair an iPhone…</strong> and <strong>Pair an iPhone</strong>. Allow Bluetooth if macOS asks.</li>
<li>On the iPhone, open <strong>Settings → Mac</strong> in faBolus and tap <strong>Pair a Mac</strong>.</li>
<li>Both show the same six digits. If they match, say so on both. If they don't, cancel on both.</li>
</ol>

An iPhone can have up to four Macs; pair each one the same way with **Pair another Mac**. A Mac has one iPhone,
and pairing another replaces it. **Forget** on either device ends a pairing.

## The menu bar

Choose the values and their order in **Settings → Menu bar**: glucose, trend, change, age, active insulin,
reservoir, battery, basal, last bolus and open alerts. macOS hides an item that doesn't fit, so choose
fewer if yours disappears.

A reading that is no longer current is grey, with its age and without its arrow: `142 · 9 min`. Any other
value past its time shows as `--`. A crossed-out phone means the iPhone isn't connected; the values keep
aging by themselves.

## The panel

| Tab | Shows |
| --- | --- |
| **Now** | Glucose with its trend, age and last 3 hours, active insulin, reservoir and pump battery, the connection, the **Bolus** button, and a bolus under way with **Cancel** |
| **Alerts** | The alerts the phone shows, with **Clear on pump**, **Dismiss**, **Acknowledge** or **Bolus** as the phone offers |
| **Chart** | The last 3, 6, 12 or 24 hours. The phone sends about the last 12 |
| **Details** | Rows you choose in **Settings → Panel** |

## Bolus

Bolusing from the Mac is off until you allow it: on the iPhone, open **Settings → Mac**, tap the Mac, and turn
on **Allow bolusing from this Mac**. Each Mac has its own switch, and forgetting a Mac or pairing it again
turns its switch off.

Anyone at your Mac while it's unlocked and your iPhone is near could then bolus. The Mac asks you to confirm
with one click, not for a password or Touch ID, so lock your Mac when you leave it.

<ol class="cx2-steps">
<li>Click the menu bar item, then <strong>Bolus</strong>.</li>
<li>Choose <strong>Carbs</strong> or <strong>Units</strong>, and type the amount or use − and +. For carbs, the panel shows the dose by the pump's own settings.</li>
<li>Click <strong>Bolus</strong> with the dose you want. If it asks <strong>Add a correction?</strong> or <strong>Reduce the bolus?</strong>, there is a button for each dose.</li>
<li>Check the dose, then click <strong>Confirm bolus</strong>. Nothing is sent before that click.</li>
</ol>

- You have 2 minutes to confirm. If the reading, the active insulin or the pump's settings change the dose
  meanwhile, go back and choose it again. Closing the panel drops a dose you haven't sent.
- The phone works a carb dose out again and checks every request, as it does for the watch. If it asks
  something, such as whether to go on with little insulin left, click **Go on** and confirm again.
- **Limit remote bolus size** and the view-only switch cover every Mac, the watch and the Live Activity
  together.
- On a Mobi you can also extend a bolus, and review one whose outcome is unknown.
- **No answer from the iPhone** means the bolus may or may not have been delivered. Check the pump (or
  faBolus on the iPhone, for a Mobi) before dosing again.

## Cancel

**Cancel** needs no confirmation and stops a bolus wherever it was started. If the pump hasn't stopped
after 5 seconds, or the iPhone isn't there to hear it, the panel says so. Then stop it on the pump, or in
faBolus on the iPhone for a Mobi.

## Notifications

The Mac posts a notification for each alert the phone announces. Turn it off in **Settings → Alerts**. If
each alert shows twice, your Mac is showing the iPhone's own notification too: turn off one of them.

The iPhone stays the alarm. The Mac hears of an alert only while the iPhone is in range and faBolus is
running on it.

## Two faBolus items in the menu bar

macOS shows the iPhone's Live Activity in the Mac's menu bar by itself. An app can't keep its own off the
Mac only, so you turn it off there. It stays on your iPhone.

- **macOS 27.3 or later:** System Settings → Menu Bar → Live Activities, and turn off faBolus.
- **macOS 26:** System Settings → Notifications → Allow notifications from iPhone, and turn off **Allow
  Live Activities from iPhone**. This covers every iPhone app's Live Activities on that Mac.

Don't use the iPhone's own Live Activities switch for faBolus: it turns it off on the iPhone too.

## What it can't do

- It works over Bluetooth, within about a room of the iPhone.
- It can't start faBolus. If you swiped faBolus away, turned Bluetooth off, or restarted the iPhone and
  haven't unlocked it, the Mac gets nothing, can't bolus, and **a cancel may not arrive**.
- Values come when the pump or CGM sends the phone something new, not every second.

## Security

The two devices make their keys while pairing and keep them in their own Keychain. Everything they send
is encrypted, and each connection uses new keys. Nothing goes over the internet or your Wi-Fi.
