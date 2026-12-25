# Safety

!!! warning "Experimental"
    faBolus is experimental, in-development software — not a medical device and not FDA-cleared. It
    is for experimental and demonstration use. Not medical advice — check every value against your pump
    and your clinician. If you build or use it, you assume all responsibility.

faBolus can tell your pump to deliver insulin. This page says what it does to keep that deliberate,
and what it leaves to the pump.

## Your pump stays in charge

- **The pump's own limits govern.** Its minimum bolus and the maximum bolus set on the pump apply to
  every dose. When faBolus knows your pump's maximum it checks against it first, so the error is clear;
  either way, the pump refuses a dose over its limit. faBolus adds no limit of its own, apart from two
  you can turn on: a limit on bolus size from the remotes (a watch, a Mac, the Live Activity), and Tia mode,
  which takes carbs only in odd numbers of grams. On a Mobi, faBolus also keeps these
  limits: a 25 U bolus at most, its extended-bolus limits, and for a temp rate no 100 % and, apart
  from 0 %, no rate under 0.1 U/hr.
- **The pump alarms on its own.** A t:slim's alarms and alerts appear on its own screen whether or not a phone
  is paired, and a Mobi beeps or vibrates. faBolus shows them too. When faBolus can't run, for example once a
  self-built app's signing has run out, its notifications, the watch and the widgets stop; the pump's
  alarms don't.
- **A Mobi relies on the phone more.** It has no screen, so faBolus is where you see its alerts and change its
  settings, and the phone repeats its alarms until you acknowledge them. Keep faBolus able to alert you: see
  [Alerts and notifications](operate/alerts.md#alerts-that-repeat-until-acknowledged). The Mobi support was built
  mostly against a simulated pump and has been only partly tested on a real Mobi. Check the pump's state after each
  change.
- **Only signed commands deliver.** A bolus is a signed Bluetooth message the pump checks before it
  acts. faBolus never changes the pump's software.
- **A Mobi's settings change only when you change them.** On a Mobi, faBolus changes the pump's settings (a temp
  rate, a profile, a limit, an alert) only when you save a change, when a Focus or a Shortcut you set up asks, or when
  [a control](remotes/siri-shortcuts.md#controls) you added to Control Center or the Lock Screen is tapped, even on a locked phone;
  each change waits for the pump to report the last one, none is sent while a bolus runs, and view only stops
  them. The one it makes on its own is keeping the pump's clock on the phone's time. A t:slim's settings are never
  changed.

## Before a bolus is sent

- **The pump is read again.** When you confirm, faBolus reads the pump's bolus settings and active
  insulin again. If the dose they give differs from the one you saw, it asks which to use.
- **You see the dose last.** A sheet shows the dose, what it's for and any notices, with a Deliver
  button. Nothing is sent until you press it.
- **Old glucose never fills a correction.** A reading past the freshness window you set is shown greyed,
  and the calculator won't correct from it unless you say so. Freshness counts from when the sensor
  measured the reading, not when faBolus received it.
- **Old pump values expire.** Active insulin older than 5 minutes and bolus settings older than 15 minutes
  aren't used without asking you.

## When an outcome is unknown

If the link drops after a bolus starts, faBolus may not know how much was delivered. Then:

- it tells you at once, and never calls the bolus failed unless the pump's history shows it never
  happened;
- it blocks every new bolus, including after the app restarts, until the pump's history settles it or
  you check the pump and confirm in the app. A Mobi has no screen to check: faBolus settles it from the
  pump's own records, or you clear it after comparing it with a fresh read of the pump's last bolus and
  active insulin.

## From the watch

- **Off by default.** Bolusing from a watch stays off until you turn it on in the app, for the Garmin and the Apple
  Watch separately, and the app asks you to confirm each time you do. One switch makes every remote view-only.
- **A deliberate confirm.** Every watch bolus needs a 1 → 2 → 3 tap in order on the watch, or on an Apple Watch one whole turn
  of the Digital Crown. A wrong tap
  starts over.
- **The phone checks every request.** A request must be less than 2 minutes old, and each one delivers at
  most once, even if it's sent again. For a carb bolus the phone works the dose out again from the pump's
  latest values and refuses it if it differs from what the watch showed by more than 0.10 U.

## From a Mac

- **Off by default.** Bolusing from the Mac stays off until you turn it on in the app, for each Mac by
  itself, and the app asks you to confirm each time you do. Forgetting a Mac turns it off for that place.
- **Anyone at your unlocked Mac could bolus** once you allow it, while your iPhone is near. Every Mac bolus
  shows its dose and needs one click on **Confirm bolus**, but no password or Touch ID. Lock your Mac when you leave it.
- **The phone checks every request**, as it does the watch's.
- **You pair it by hand.** Both devices must show the same six digits, and everything between them is
  encrypted.
- **It needs the iPhone in range with faBolus running.** Otherwise a cancel from the Mac may not arrive,
  and the Mac says so. Use the pump, or faBolus on the iPhone for a Mobi.

## Always available

- **Cancel** is never refused: from Home or the Bolus tab while a bolus delivers, from the watch, the Live
  Activity or a Mac. It goes ahead of everything waiting to be sent, after the one request already on its way to
  the pump.
- **Stop insulin**, on a Mobi's Pump tab, isn't blocked by view only or by another change under way.
- **View only** stops the phone from bolusing or changing the pump. Cancelling and clearing alerts still work.
- **While insulin is stopped**, faBolus holds a bolus from every device until it's resumed.

## One controller at a time

The pump pairs with one app at a time. While faBolus is paired, no other app is, and switching
means pairing again: a new code on a t:slim, the charging pad on a Mobi. See [Pair your pump](setup/pairing.md).

!!! note "Independent project"
    faBolus is not affiliated with Tandem Diabetes Care or Dexcom. See the [FAQ](faq.md).
