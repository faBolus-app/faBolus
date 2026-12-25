# Changelog

Notable changes to faBolus. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the version in `Config.xcconfig` follows [Semantic Versioning](https://semver.org/).

faBolus is experimental, in-development software — not a medical device and not FDA-cleared. It is for
experimental and demonstration use.

## [Unreleased]

### Added

- While the pump reports insulin stopped, faBolus holds a bolus until it's resumed, from the phone, the Lock Screen, the watch
  and the Mac. Basal-IQ pausing basal doesn't hold one. Home and the Bolus tab say that insulin is stopped.
- **Change cartridge** goes through the whole change on a Mobi in five steps, and ends by resuming insulin. Each step can
  still be done on its own. A short moving drawing shows what to do with your hands, and stands still with Reduce Motion.
- Settings has a search that finds every setting, by its name or by one it had before.
- **Cancel bolus** is on the Bolus tab too.
- Alerts are listed by what they warn of. Each says whether the pump or faBolus raised it, and links to its settings. On a
  t:slim, each of the pump's glucose alerts and its sensor alerts has its own switch, which starts as the old one was set.
- Leaving a pump page with a change that wasn't saved asks first.
- History shows sensor sessions and calibrations, with a CGM filter.
- faBolus can send a copy of the pump's records to your own Nightscout site (15.0.7 or newer): boluses and carbs, basal,
  glucose with the pump's trend arrow, fingersticks and calibrations, Exercise and Sleep, pump status and changes, and the
  active profile, each with its own switch, all off to start. The backup CGM's readings can fill in where the pump has none. Nothing comes back from the site.
- **Quiet now** asks how long, starting with your wake time, and ends by itself. Home says while alerts are quiet or off, and
  ends it from there.
- Shortcuts can turn quiet mode on, with an end, and off: **Turn On Quiet** and **Turn Off Quiet**.
- After a pump is first paired, faBolus shows the few things worth setting: notifications, a backup CGM, the Live Activity and
  your devices. Find it again in **Help & data**.
- **Report a problem** in Help & data offers the diagnostics file and opens the feedback page.
- After a Mobi is first paired, faBolus says that its alerts are read and cleared on the iPhone, even if the general note was
  read before.
- An **Apple Watch** app, as an optional part of the build (`FABOLUS_APPLE_WATCH=1`), with the Garmin's screens, bolus steps
  and alerts, and complications for glucose, active insulin, reservoir and battery. It is a remote of the iPhone; bolusing
  from it starts off, with its own switch. Not yet tried on a real watch.
- The Apple Watch can be made to ask for its passcode before a bolus, unless it has stayed on your wrist since you unlocked it.
  Off at first.
- The Apple Watch can read glucose by itself while the iPhone is out of reach, to look at only: from a Dexcom G7 or ONE+
  alongside Dexcom's own watch app, and from Dexcom Share. Both off at first.
- On the Apple Watch a bolus is confirmed with one whole turn of the Digital Crown, or 1 → 2 → 3 with VoiceOver or Switch
  Control on.
- A **Glucose chart** complication for the Apple Watch. The watch face's daily updates go where they are looked at: fewer at
  night, and one early when glucose has moved 20 mg/dL.
- The diagnostics file lists what was sent to the Apple Watch over the last day and how old each reading was, with no glucose
  values.
- **Controls** for Control Center, the Lock Screen and the Action button: quiet mode, and Exercise and Sleep on a pump with no
  screen of its own. An Apple Watch on watchOS 26 can offer them too, along with one that opens its bolus screen.
- The diagnostics export keeps the app's earlier runs: for each, its build, how the watch link did and when it was stuck. A
  restart no longer clears what led up to it.

### Changed

- Less is sent to a Garmin watch, above all when it has just come back in reach, as Garmin's iPhone software can stop sending
  when Bluetooth drops during a message: its settings only when it lacks them, the chart once the connection has held, and
  the pump's newer readings alone at most every 10 seconds. A new glucose, alerts, bolus results and answers to the watch
  still go at once.
- A Garmin watch that missed readings is sent only those, not its whole chart, and the chart takes half the room it did. The
  phone, the watch and the Mac app must be updated together: an older one can't read the new chart.
- Opening faBolus replaces a Live Activity over an hour old, so iOS's 8 hours start again. Shortly before they are up, faBolus
  ends the card itself, saying to open faBolus, rather than leave an old reading on the Lock Screen.
- The tabs are Home, Bolus, Pump, History and Settings, on every pump. The Pump tab has everything that changes the pump;
  Settings changes only the app, in six pages. The open alerts are behind the bell on Home.
- The backup CGM's urgent low sounds in quiet mode on a new install. If you already use faBolus, Home asks you once.
- Hue lights say when they do nothing by day, and each alert page says when its alerts light them.
- One name for each setting wherever it shows, and in search: Low insulin & reminders, Pump sounds & snooze, Pump's glucose
  alerts, Backup CGM urgent low, Live Activity (was Lock Screen), Largest bolus from other devices. Old names still find them.
- **Alerts while quiet** has the same rows as Alerts, so Control-IQ low is with the other lows. Each starts as it was set.
- Settings search knows more everyday words, and names what can only be changed on a t:slim's own screen.
- The alert pages say which alerts can't be turned off: on a Mobi, **Always alert you** and **You can change**; on a t:slim, that
  the pump sounds them whatever this iPhone shows. Alerts says how many are hidden.
- **Where you can bolus** has one control for each device: **View only** or **Can bolus**. Before, a device could be on while
  another switch stopped it.
- On every page that changes a Mobi, **Save** is at the top right and opens once there is a change; the pump's answer shows at the
  bottom. Snooze has its own place on Pump sounds & snooze, and says what it does.
- The backup CGM is in **Connected devices** too.
- **Bedtime check** has one switch at the top. Off, it keeps what started it.
- **Other notices** shows only when there is one to set.
- A Mobi's own alerts always come to the phone and have no switch there, since that is the only place to clear them.
  They could be turned off before, and then not be cleared.
- Every place that may bolus is allowed on one page, **Where you can bolus**, with view only.
- Questions show in the middle of the screen, with Cancel always there and buttons that say what they do.
- Shorter text throughout, and one name for each thing: Review, Clear, Resume, Fill, View only, Pump button bolus.
- On a new install, Home starts with its details folded, and faBolus says what its notifications are before iOS asks to
  allow them.
- The clock screen's running bolus is one of the choices of each place.

- A new app icon on the iPhone and the Mac: a "b" for bolus with a signal leaving its corner. It follows the light, dark, clear
  and tinted Home Screen looks, and the website's logo matches.
- On the Mac, active insulin and a bolus have marks of their own; both were a drop, which now means glucose alone.

### Fixed

- Exercise, Sleep and pump sound changes made by a Focus or a Shortcut are checked again when their turn to go to the
  pump comes. Before, one held up behind another request could go up to 30 seconds after its minute had passed, its
  Focus had ended or its Shortcut was stopped.
- LOW and HIGH readings in the pump's history are kept, as 39 and 401 mg/dL. Before, a Dexcom G6's left a gap in the
  chart and were missing from the time-in-range statistics.
- Readings the pump gets late, after a sensor dropout, show at the times they were measured. Before, they were all put at
  the time they arrived, and only one of them showed.

## [0.4.0] — 2026-11-01

A new app, rebuilt from the ground up. It keeps the earlier app's bundle ID but none of its data.

### Added

- A Live Activity on the Lock Screen and in the Dynamic Island, in two styles, with a choice of fields
  and chart. It greys out as soon as its first value is too old.
- Touch the dashboard chart to read the time, glucose, active insulin and bolus at that moment.
- A backup CGM read directly from a Dexcom G6 or G7 alongside the Dexcom app, besides Dexcom Share, with
  a test button and a session log export.
- One set of freshness windows for glucose and pump status, used by the phone, the watch, the widgets and
  the Live Activity.
- The logbook is kept on the phone and survives restarts, with the pump's own names for Control-IQ's
  rejected auto-boluses and declined corrections, and an optional "Last auto-correction" row.
- Clearing a pump alert from the phone is learned per pump: "Try clearing from phone" until the pump has
  accepted a clear, then "Clear".
- A notification's Clear action works from the Lock Screen even when the app wasn't running.
- Export diagnostics: the pump and watch connection history, the pump's identity, alerts and bolus
  outcomes.

### Changed

- The first launch removes everything the earlier app stored: settings, pump pairing, Dexcom Share login
  and history. Pair the pump again.
- The phone and the watch speak a new message format (protocol version 2), tested against messages the
  phone's own code writes. An earlier watch app shows "Update watch app"; update both together.
- A bolus whose outcome is unknown blocks new boluses across restarts, until pump history settles it or
  you confirm on the pump. It's never called failed unless history shows it didn't happen.
- The pump's own limits govern: the app's 25 U ceiling is gone, and bolusing no longer waits until the
  pump's maximum has been read.
- Confirm reads the pump's bolus settings and active insulin again, and the dose is shown on a last
  sheet, with its notices, before it's sent.
- Notifications are one switch per kind, with fixed urgency.
- Turning on bolusing from the watch asks for confirmation each time.
- The pump library, TandemKit, is fetched by Xcode at its 0.4.0 release; there's no sibling clone.

### Removed

- The Quick Bolus widget: widgets and the Live Activity only show.
- The watch's bolus passcode. The 1 → 2 → 3 confirm, the read-only switch and the phone's checks remain.
- Child mode and the settings lock.
- The watch's analog clock face and complication display setting.
- Snooze and the daily notification budget.
- The Control-IQ zone display, until the value it reads is verified.
- mmol/L: glucose is shown in mg/dL.
- iPad.

## Before 0.4.0

Builds 0.1.0 to 0.3.0 were of an earlier app, which isn't part of this repository.

[Unreleased]: https://github.com/faBolus-app/faBolus/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/faBolus-app/faBolus/releases/tag/v0.4.0
