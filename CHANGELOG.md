# Changelog

Notable changes to faBolus. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the version in `Config.xcconfig` follows [Semantic Versioning](https://semver.org/).

faBolus is experimental, in-development software — not a medical device and not FDA-cleared. It is for
experimental and demonstration use.

## [Unreleased]

### Added

- A notice, and a line in Settings → Watch, when Garmin's software on the iPhone stops sending to the watch, which then
  says "No reply from faBolus" until faBolus is closed and opened again. The diagnostics export says so too.
- The watch's clock screen shows what you choose around the time and glucose, in up to eight places, or nothing:
  reservoir, pump battery (with charging), active insulin, basal, Control-IQ, the last bolus, sensor time, alerts and
  the link from the phone, and the watch's own battery, heart rate, steps, date and more, each as an icon, a value or
  both, with a circle that fills with what's left. Settings › Watch › Screens and chart › Clock screen, with a preview.
  The time can be digital or analog, with a choice of hands and dial (or no ticks), a second hand or none, and the
  glucose as a number or a dial of its own. The date and a digital time, as before, until you choose. An old value shows as "--" and never as a level. The config carries it
  as `clock`, which an earlier watch app ignores, and the status a cartridge's size and low, and when the sensor ends.
- The watch's clock screen can show a bolus: a drop at the place you choose fills as it delivers, then gets a check once
  the pump reports one sent from the watch as delivered. A tap on it opens the bolus screen. The watch can also go to
  the clock screen after a bolus is sent, rather than the bolus screen (Settings › Watch). Both are off until chosen, and
  the config carries them as `clock.bolus` and `bolus.afterSend`, which an earlier watch app ignores.
- faBolus for Mac, a menu bar app: glucose and other values you choose in the menu bar, and a panel with the chart,
  details, alerts and a Cancel for any bolus. It pairs with the iPhone over Bluetooth in **Settings → Mac**, encrypted,
  and never talks to the pump. Bolusing from it, in carbs or units with the watch's questions and a Confirm button, is off
  until you allow it on the iPhone, for each Mac by itself; an iPhone can have up to four. The menu bar marks a bolus
  going in, wherever it was started, one to check, and open alerts; the most serious alert is first on the panel, with its
  buttons; and a slim panel takes less than half the height. Tested against the simulated pump only.
- A Mobi's pump information screen, with each processor's software (ARM, BLE, MSP) as read on the current
  connection, the licences, a link to Tandem's Mobi user guide, the pump's CGM alert levels on the glucose chart (off
  by default) and the full-screen alarm, whose Acknowledge also asks the pump, once, to clear an alarm it still
  reports, the alarm's Alerts row saying when the pump hasn't (built against the simulated Mobi).
- Calibrating a Mobi's Dexcom from the phone, then the offer to bolus from that fingerstick, and the CGM history and
  details (built against the simulated Mobi).
- Debug builds only: a pump sound test, which sets a kind of the pump's sounds to a level, beeps the pump and puts its
  own sounds back (built against the simulated Mobi).
- Debug builds only: a developer menu for a Mobi like Tandem's (pump information, the link, logs, overrides, a request
  delay, factory reset and shelf mode).
- A Mobi's CGM sensor type and Rejoin G7 from the phone, as Tandem's Mobi app offers them (built against the simulated
  Mobi).
- A Mobi's pump sounds from a Focus or a Shortcut: each kind (alarms, alerts, CGM alerts, reminders, bolus, quick bolus)
  set on its own, by faBolus's Focus filter while the Focus lasts, then put back, or by the Set Pump Sounds action. A
  notice says so when they haven't been put back 15 minutes later. Off until Focus and
  Shortcuts is turned on in Pump sounds & volume (built against the simulated Mobi).
- The volume of a Mobi's sounds: a loud, medium or low beep, or vibrate, for each kind, and a soft beep for CGM alerts,
  in Settings, Alerts & sounds, Pump sounds & volume. Tandem's app has no quieter beeps, and none has been tested on a
  real Mobi.
- A Mobi's sounds and alert snooze from the phone, from the pump alerts screen (built against the simulated Mobi).
- A Mobi's quick bolus settings (the pump button's step, in units or grams) from the phone (built against the
  simulated Mobi).
- A Mobi's Control-IQ settings (on or off, weight and total daily insulin) from the phone (built against the simulated
  Mobi).
- A Mobi's delivery limits (maximum bolus and basal limit) from the phone (built against the simulated Mobi).
- A Mobi's CGM alerts (high, low, rise, fall and no sensor readings) from the phone (built against the simulated
  Mobi).
- A write TandemKit won't build from its values (a temp rate, a cannula fill, a sleep schedule, an alert or a
  reminder) sends nothing, and every value faBolus offers is tested to build.
- A Mobi's low insulin alert, Auto-Off and reminders (glucose after a bolus, missed meal boluses, site change) from
  the phone, as Tandem's Mobi app sets them (built against the simulated Mobi).
- A Mobi's personal profiles from the phone: create, rename, copy, activate and delete a profile and edit its
  segments, each refused while a bolus runs and checked against a whole read of every profile (built against the
  simulated Mobi).
- Shortcuts actions that start and stop Exercise and Sleep on a Mobi, with a guide to a workout automation, and a mark
  on a Mobi's dashboard card and in the Live Activity (a t:slim's too) for a running Exercise or Sleep, whoever started
  it, with a wand for one a Focus or a Shortcut started. VoiceOver reads the wand's mark everywhere, and the plain
  one in the Live Activity, which may not show the Control-IQ value (built against the simulated Mobi).
- Exercise and Sleep can follow an iPhone Focus on a Mobi: the Focus's faBolus filter starts the activity, and its end
  stops what faBolus started. Off until turned on in faBolus ("Focus and Shortcuts"); every step goes in the logbook,
  and a failure is a notice too, a stop still waiting for the pump 15 minutes after the Focus ended among them, posted
  then by iOS if faBolus isn't running, once either way, and withdrawn once the stop goes or is given up (built against
  the simulated Mobi).
- Control-IQ Exercise and Sleep, and the two sleep schedules, on a Mobi's Actions tab as Tandem's Mobi app offers them
  (built against the simulated Mobi): held while a bolus runs and until a read settles the last write. A Control-IQ
  read too old to count shows its activity marked old, with the switches closed. A schedule the pump has never set
  gets no suggested times: Save waits until you pick a start and an end.
- On a Mobi, an Actions tab with a temporary basal rate (start and end, the percent kept between Tandem's Mobi app's
  floor of 0.1 U/hr and the basal limit), with stopping and resuming insulin and the cartridge moved there from
  Settings → Pump (built against the simulated Mobi). Each write holds the next until a read shows what the pump did,
  and none goes while a bolus runs or a dose is being prepared.
- faBolus connects to and boluses a **Tandem Mobi** as well as a t:slim X2 (at firmware API 3.8 up to below 4.0,
  as Tandem's Mobi app takes it). This is new and hasn't been tested on a real Mobi yet: the Mobi parts listed
  below were built against a simulated Mobi. The watch and the Live Activity bolus a Mobi too.
- A pump with no screen of its own is stopped, resumed and loaded from the Actions tab, as Tandem's Mobi app
  does (built against the simulated Mobi): stopping and restarting insulin
  (refused without a cartridge or with its tubing unprimed), and "Cartridge and priming", which replaces the
  cartridge, primes the tubing while you hold the pump button and primes the cannula (0.1 to 1.0 U), each only with insulin
  stopped, following what the pump reports at every step, then offers to resume. A t:slim is still loaded on the
  pump.
- A pump with no screen of its own has its Dexcom sensor managed from Settings → CGM & backup → Pump CGM, as
  Tandem's Mobi app does (built against the simulated Mobi): a G6's transmitter
  ID (entered twice), Start Sensor with or without its sensor code, a G7 paired with its 4-digit code (entered
  twice), and Stop Sensor after two questions. A t:slim's sensor is still managed on the pump.
- A pump with no screen of its own keeps its clock on the phone's local time, time zone changes included
  (built against the simulated Mobi). faBolus sets it once it is a minute or
  more off, but never while a bolus is going or a bolus's outcome is unsettled, and only after it has the
  pump's whole history, so no record is redated. Each change comes with a notice saying how far the clock moved
  (Settings → Notifications → Pump clock set) and an entry in the logbook. Read-only mode stops it. A t:slim's
  clock is never set.
- Managing a pump with no screen of its own, built against the simulated Mobi.
  Closing a malfunction's full-screen message sends the pump its acknowledgement, as Tandem's Mobi app does; the
  Alerts tab shows whether the pump took it and offers it again until it has. Unpairing tells the pump to forget
  the phone before faBolus forgets the pump, whatever it answers. Settings → Pump has "Beep the pump", which makes the
  pump beep and vibrate so you can find it, locked for 10 seconds after each press. A t:slim gets none of these.
- Before faBolus lets go of a Mobi (unpairing it, a full reset, or pairing a different pump in its place), it warns
  that pairing the Mobi again, to faBolus or to Tandem's app, needs its charging pad, which is the only way into
  pairing mode. Both of a Mobi's unpair questions show it. Nothing is sent or forgotten until the user goes on past
  that warning. A t:slim pairs from its own screen, so its questions are unchanged. Pairing a different pump in a
  Mobi's place unpairs the Mobi as the unpair button does: one that can be reached is told to forget the phone
  first, one that can't is forgotten with nothing sent, and neither is let go while a bolus is in flight on it.
  The question says that if the new pump then doesn't pair, no pump will be paired, and a Mobi in range gets up to
  35 s to come back and be told.

- A bolus on a pump with no screen of its own, built against the simulated Mobi. A bolus whose outcome is unknown is settled from the pump's own records at once and on every
  reconnect: the bolus running, its last-bolus record, its bolus counter, then history. What they can't settle
  stays blocked, across restarts, until you review it in faBolus beside the pump's last bolus and active
  insulin read just then, and clear it. An extended bolus (part now, the rest over 15 minutes to 8 hours, or up
  to 2 with Control-IQ on) can be chosen at review and is reviewed again before it goes; a t:slim is never offered
  one. A Mobi's own CGM reading never fills a correction, as the pump reports no sensor state with it: type a
  BG to correct.
- During an extended bolus's later part a Mobi can be given a bolus all now from the phone, as Tandem's Mobi
  app allows. Each bolus keeps its own outcome; the dashboard then shows a Cancel button for each, naming the
  bolus it stops, and a second extended bolus isn't offered until the first ends or is cancelled. A t:slim never
  runs an extended bolus, so it still takes one bolus at a time.
- The watch and the Live Activity bolus a pump with no screen of its own too, once the build delivers to one.
  On the watch, its CGM reading says it doesn't correct and the dose is carbs only; an extended bolus can be
  chosen and its split is shown for a second look before it goes, and the phone refuses any other split; an
  extended bolus shows as going, with its Cancel, all through its later part, during which the watch may bolus
  again as the phone may (its Cancel then stops that bolus first, the next one the later part) but isn't offered
  a second extended bolus; and a bolus whose outcome is
  unknown can be reviewed on the watch beside the pump's last bolus and active insulin read just then, and
  cleared there, by the same two-minute rule as on the phone. The phone's words to the watch name faBolus,
  never the pump's screen, for such a pump. A watch app from before this is told such a pump is bolused from the
  phone only, and its requests are refused. A Cancel pressed on the watch for a bolus, or on the Live Activity's result
  for one, stops only that bolus, at whatever stage it is, never an extended bolus's later part beside it.
- Alerts that repeat until acknowledged, for a pump without its own screen: pump alarms, malfunctions and
  the backup urgent low sound as an alarm through silent mode (a Critical Alert in a build with Apple's
  entitlement, else an iOS alarm on iOS 26 and later, else a sound the app plays while it runs), and pump
  and CGM alerts and an unknown bolus outcome repeat every 5 minutes (or 2, 10 or 30, or not at all, your
  choice in Settings → Notifications → Repeat every; with Don't repeat an alarm rings once and an unknown
  bolus outcome still repeats every 5 minutes until it's settled or cleared), until you tap or swipe the
  notification, stop the alarm or acknowledge it in the Alerts tab or on the watch. Each kind's repeat and
  each alarm sound can be turned down or off. A Mobi uses it; a t:slim sounds its own
  alarms, so its alerts still come once. Settings → Notifications → Permissions shows notifications, Time Sensitive,
  Critical Alerts and Alarms, and warns when nothing would sound an alarm with the app closed.
- Alerts for a pump with no screen of its own, built against the simulated Mobi. Dismissing one of its alerts on the phone or the watch sends the pump its acknowledgement, and the
  alert shows as cleared only once the pump's next read no longer lists it. Its alarms repeat until
  acknowledged. A malfunction comes up full screen with the part that failed, Tandem's code and the support
  number to call. Each move of faBolus to the foreground with the pump connected tells the pump the user is
  there (UserInteraction), and clears an Auto-Off alert once the pump takes it; opening the watch app or
  pressing anything on it tells the pump too, but leaves an Auto-Off alert for the user to dismiss there.
  The watch can acknowledge an alert that repeats on the phone: the remote protocol's `acknowledge` alert
  action, and the poll's `userActed`.
- Settings → Notifications → faBolus alerts turns every notification and alarm off at once but the bolus
  result, for someone who gets the same alerts from another app: a bolus's result answers the user's own
  dose, which no other app can report, so it always comes. The app still shows everything
  and an unknown bolus outcome still blocks the next bolus.
- Tia mode (Settings → Bolus & entry, off by default): carbs are odd numbers of grams on the phone, the
  Live Activity and the watch. Where a step or an entry lands on an even amount it goes a gram down, or up
  if chosen there: with a 5 g step, 5, 9, 15, 19 g rounding down. An even amount typed on the phone is dosed
  as the odd one, says so under the field, and becomes it when the keyboard's Done is tapped; the missed-meal pre-fill
  starts odd. A dose with an even amount is refused from every surface, so a watch that hasn't had the
  setting yet can't send one. Zero (a correction only) and carbs entered on the pump are unchanged. The
  watch gets it as the config's `bolus.oddCarbs` (`down` or `up`, absent when off).
- Siri and Shortcuts: read-only actions for glucose (marked stale with its age once past its window, never
  as current), the glucose readings and time in range over the last 1 to 24 hours, active insulin, insulin
  remaining, pump battery, basal, Control-IQ, the last bolus, alerts, the pump connection, the CGM, and
  everything at once, with Siri phrases for the most used. They read what faBolus saved for its widgets,
  so they answer whether or not it is running. None can bolus or change anything, and none reads the pump.
  Right after iOS starts faBolus to answer, an action waits up to 8 s for the pump's first reads. The last
  bolus includes boluses given on the pump, from its history.
- Bedtime check (Settings → Bedtime check): when Control-IQ Sleep starts, a Focus with faBolus's filter
  turns on, or at a time you set (any of them, once a night), faBolus looks at what it has read from the
  pump for anything likely to alert before your wake time that you can deal with now: insulin reaching the
  pump's low-insulin level or running out, the pump battery near its low-power level, the CGM sensor's
  session ending, a G6 transmitter's battery, and Auto-Off. One time-sensitive notification lists each
  thing in plain words with what to do, and goes to the watch in a shorter form that fits its screen;
  nothing is sent when nothing needs doing.
  The wake time can follow the pump's Sleep schedule. The notification can be turned off while the check
  still runs: the Hue lights show it (a new "Bedtime check" color), and a Bedtime Check action in Shortcuts
  returns what it found. Read only: it sends the pump nothing.
- The faBolus Focus filter is now "faBolus at night", with a switch for the Hue night lights and one for
  the bedtime check. A Focus that had the Hue filter needs it added again.
- Quiet mode (Settings → Notifications): turned on by hand or by a Focus's filter, it brings faBolus's
  notifications silently, and the watch doesn't vibrate, except the kinds you let alert while quiet (the
  bedtime check by default; the bolus result always alerts). Allow faBolus in your Sleep Focus and get only those.
- The pump's CGM session time left and a G6 transmitter's battery (CGM status B, read in place of form A
  from API 3.2 to 4.0, as t:connect does), the low-insulin alert level, Auto-Off and tonight's Sleep
  schedule (PumpSettings and the Sleep schedules, read hourly) as Details rows, and the sensor's time left
  as a status pill. All off by default.
- Hue lights (Settings → Hue lights): Philips Hue lights show the current glucose band's color, or stay as
  you left them until an alert and then show its color. Day and night modes, each with its own
  brightness (night defaults to the faintest), night turned on by hand or by a Focus filter; alert colors
  follow the pump and the app's checks, not the notification settings; each light goes back to what it was
  when faBolus lets go. Informational only, over the bridge's local API.
- The Live Activity shows a bolus going from any source ("Bolusing 2.40 U" under the glucose, the dose
  beside it in the Dynamic Island and the Mac's pill, and under the curve on CarPlay and the Apple Watch),
  so someone in the car can see a bolus is happening. It shows for up to 3 minutes after the pump's bolus
  status was last read.
- Bolus from the Live Activity, off until allowed in Settings → Live Activity: the watch's steps (the
  amount with − and +, the calculator's questions, a review, 1 → 2 → 3, the pump's confirmations, the
  result with Cancel), checked by the phone as a remote's request. iOS asks for an unlock at 1 → 2 → 3 and to clear an alert on
  the pump; choosing the dose works with the phone locked. Works on
  the Lock Screen, in the Dynamic Island and from the Mac's menu bar; CarPlay and the Apple Watch show it
  without buttons.
- The Live Activity shows the open pump alerts and clears one on the pump where the watch could, cancels a
  bolus from any source, cycles its chart span, and has a Last bolus field, a Slim style, and a choice of
  what the Dynamic Island and the Mac's menu bar show beside the glucose.

- CarPlay and the Apple Watch's Smart Stack show the recent curve under the glucose.
- Settings → Watch → Say when the phone can't hear the watch (on by default). The watch notices when its
  messages stop reaching the phone while the phone's still arrive, holds its bolus button and says to
  restart the watch; turning this off mutes that. It reaches the watch as the config's
  `bolus.muteOneWayNotice`, written only when muted. New golden fixture config-mute-one-way.
- Settings → Bolus & entry → Auto-accept corrections (off by default) answers the calculator's correction
  question yes: the phone's bolus screen chooses the corrected dose (both still show), and the watch and the
  Live Activity skip the question. Stale or pump-flagged readings still add no correction, and every other
  prompt and the final confirmation are unchanged. The watch gets it as the config's
  `bolus.autoAcceptCorrection`, written only when on.

### Changed

- A new alert reaches the watch sooner. It goes ahead of routine traffic: before the settings a reconnected watch is
  sent, at once rather than after a wait that earlier failed sends set (up to 45 s), and past a send that has stalled
  (up to 40 s) unless that send already carries it, with at most three sends out at a time. A bolus outcome still goes
  first, and never waits longer because an alert went ahead. A watch that is busy no longer loses the alert after
  three tries in a few seconds: it's tried eight times over two to three minutes. With faBolus in the background, it
  asks iOS for time to finish sending the alert, instead of waiting for whatever wakes it next.
- The diagnostics export times each alert's way to the watch: raised, given to the link (and what it waited on), sent
  and delivered, with no title or value.
- TandemKit 0.23.0: an earlier refusal no longer holds back canceling a bolus or, on a Mobi, stopping insulin. Before,
  two refusals of one could leave later ones unsent for the rest of the connection, and on a Mobi one that dropped
  the link could keep Stop Insulin from going during a bolus. A G6 or G7 sensor start is also not sent when its code
  doesn't fit the message.
- TandemKit 0.22.0, which adds a Mobi's settings writes (each sent only to a Mobi) and builds a write only from
  values in its own ranges: a write it won't build is not sent. A short or empty reply to a write never counts
  as taken; it ends unconfirmed or refused.
- TandemKit 0.21.0, which adds a Mobi's PrimeTubingSuspend (ending a tubing fill before a cartridge change);
  from 0.20.0, a Mobi's malfunction acknowledgement; and from 0.19.0, a Mobi's management writes. A t:slim is
  sent none of them.
- TandemKit 0.18.0. The link checks the pump's model number and, for a Mobi, its API version and pairing
  code kind; the app says which it was when it refuses one ("The pump didn't report a Mobi's model
  number…", "faBolus doesn't connect to this Mobi at its firmware's API version 3.6.", "A Mobi pairs only
  with a 6-digit code…"). A t:slim connects as before. A signed reply whose signature doesn't verify
  (possible only on a Mobi) is taken as no answer, never as the pump's success or refusal: a bolus whose
  start it answers has an unknown outcome. This build still connects only to a t:slim X2.
- faBolus reads the pump much less often, to save the pump's battery. As in Tandem's apps, it waits for
  the pump to say what changed instead of reading on a timer: alerts every 15 s and the rest every minute
  were about 2,000 exchanges an hour, now about 400. Status is read every 4 minutes (inside the shortest
  stale window), the clock and the history log's status every minute as Mobi does, and history synced after
  a bolus, basal change, BG entry, CGM reading, clock change, suspend or resume rather than after every
  notice. While a bolus goes, from any source, alerts are read every 15 s and status every minute. A new
  CGM reading is read when the pump's CGM notice comes, not by reading every 10 s around its time. The
  widgets and the Live Activity say no pump is connected after 10 minutes without word from the app
  (was 6), which holds two of the 4-minute status reads.
- Every glucose plot (the dashboard chart, the widgets, the Live Activity and the watch) draws in the plot
  range from Settings, and in one plot style, Dots or Line (Settings → Display & chart; Dots by default, so
  the widgets and the Live Activity, which drew a line, now draw dots). A reading above the ceiling or
  below the floor is drawn at that edge, so it can't pass for a reading at the edge: a hollow ring among
  dots, a dotted run in a line. A line doesn't join readings more than 15 minutes apart. The chart's
  readout says each reading's own value. The Live Activity and the widgets used a fixed range before.
- The widgets' and Live Activity's small charts colour the line by zone, without the green band, and the
  Live Activity's curve fades behind the glucose and the corner text.
- The Chips style shows every chosen field; it hid the ones the Curve style's corner shows.
- The Live Activity's chart spans are 3, 6 and 8 hours (were 1 to 6); a saved span becomes the nearest.

### Removed

- The Live Activity's Bolus button that only opened the app.

### Fixed

- A Mobi's trend arrow no longer goes missing beside the glucose. It is read with the first readings of each
  connection, not 20 seconds later; read again when a new reading arrives just behind it; and kept when the same
  reading is read again. The watch and the Live Activity follow.
- An Exercise or Sleep Shortcut that has to start faBolus first now works: it asks a Mobi for what it needs as soon as
  it connects. It used to wait for the timed reads, which come 20 seconds into a connection, and gave up just before
  them, sending nothing.
- An alert that cleared and came back while the watch was out of reach is announced on the watch again: the watch is
  first shown it gone. It used to stay silent, because the watch announces an alert once until it sees it leave.
- The dashboard's Details card shows every row chosen in Settings › Display, in order, and nothing else. A row a
  status pill also showed was left out, as was one with no value yet (it now reads "—"), and a Mobi's own rows
  (delivery, Control-IQ, CGM, pump time) couldn't be removed; Basal rate, Control-IQ and Pump time are now rows
  like any other. The watch's Details screen likewise: Alerts and App version can be moved or removed, and Basal
  rate added. Either list can be emptied.
- A profile segment that needs two "Save anyway" answers (no target or correction factor, and a basal of 0) asks both
  and is saved; answering the first closed the dialog and saved nothing.
- A Control-IQ stop for a Focus that ended, sent just as its overdue notice was due and never confirmed because the
  pump went out of reach, is told after another 15 minutes. It was never told.
- A cancel held back with the pump connected says it wasn't confirmed, never that the pump isn't connected.
- Running an Exercise or Sleep Shortcut no longer crashes a build made with Xcode 26.6.
- The release configuration compiles again.
- A Mobi's "Bolus outcome unknown" banner on the dashboard says to review it in faBolus, not to check the pump.
- A Dexcom Share reading whose time doesn't read is refused rather than crashing the app.
- A 0.1 U cannula fill reached by stepping down is sent rather than refused.
- On a pump with no screen whose history the phone hadn't read yet, a bolus all now cancelled during an extended
  bolus's later part stayed "delivering" until the later part ended, up to hours: it blocked the next bolus and
  its Live Activity card couldn't be closed. The search that settles it now reads the pump's history at once,
  and the bolus shows as stopped with what went in. A history sync waiting on a read held back while a bolus is
  followed steps aside instead of holding up that search.
- "Can't hold a connection to this pump" came on the phone and the watch whenever the phone and pump were
  apart for a minute or so, and after brief drops nearby, and again after every episode. It now comes only
  when the pump connects and drops the link three times in a row without it holding (TandemKit 0.17.0
  doesn't count a pump that's only out of reach; the Pump disconnected notices cover that), and at most once
  every 4 hours.
- A running CGM session showed as inactive, without when the sensor started or was last calibrated, and one
  still starting showed as active: TandemKit took the pump's session state 1 (start pending) for active.
  faBolus now uses TandemKit 0.16.1, which takes 2, as pumpX2 and t:connect do; the bedtime check's estimate
  of when the sensor ends reads it too.
- The dashboard's Last bolus, the Live Activity's Last bolus field and the watch's missed a bolus given on
  the pump's own screen: the pump is asked for its last bolus only after one from faBolus. They now show the
  newer of that and the pump's history, as Siri does, once the history is synced (about a minute).
- Control-IQ and the CGM sensor session were shown stale between their 10-minute reads when "mark stale
  after" was under 11 minutes. On the phone, the widgets and the Live Activity they now go stale only after
  their read interval and a minute.
- Live Activity taps from a Mac count once: iOS runs a tap relayed from the Mac twice on the phone, so + added
  two carb increments, +10 added 20 g, and a repeated 2 started the 1 → 2 → 3 count over. Each step now
  applies only to the value it was drawn on, so a repeat, or a second tap before the card is redrawn,
  changes nothing. Taps answer in about a second: iOS held every tap as running for 3 seconds after faBolus
  had answered (it waited for the button to start a Live Activity), and pulsed the values all that time.
  On iOS 26 the buttons are now intents iOS doesn't hold.
- A link drop in the middle of a history sync shows the sync paused, as it should, rather than "The
  pump's history couldn't be read." until the next connection. Which one showed depended on whether the
  phone heard of the drop before the failed read came back.
- The chart's basal line is drawn with Control-IQ on. It came only from the pump's Basal Rate Change
  records, which the pump writes few of for Control-IQ's changes, so after a re-pairing the line could be
  missing for hours; it now also comes from the Basal Delivery record the pump writes every five minutes.
- A swipe that starts on the chart scrolls the dashboard. Pressing and holding the chart still shows the
  readout, but a finger that moves first no longer gets held by it.
- The reading's age on the Live Activity, CarPlay, the Apple Watch's Smart Stack and the Home Screen widgets
  counts on in whole minutes ("2 minutes ago"), without a seconds count.
- The Live Activity's bolus screens answer taps promptly: a second − or + before the card redraws counts,
  every tap updates the card (so iOS's pending look always clears), the app waits for the update before
  the tap's action ends, only the changing number shows as pending rather than the whole card, the entry
  screen keeps its size when switching mode, the steps are larger targets, and a tap that misses a button
  while a bolus or alert screen is up no longer opens the app.
- A bolus record that couldn't be read at launch is no longer overwritten when a watch request is refused or
  a watch cancel is recorded. It was replaced by an empty record, so the next launch forgot any unknown
  bolus it held and stopped blocking new boluses. Only "I checked the pump" writes over it.
- A second Live Activity no longer appears beside one iOS ended. iOS ends a Live Activity after 8 hours but
  leaves it frozen on the Lock Screen for up to 4 more, and opening the app then started a new one beside
  it. Now any card iOS still lists is ended before a new one starts, an extra card is ended on the next
  update, switching the Live Activity off removes an ended card too, and while the app is open a card is
  replaced before it reaches 8 hours.
- A bolus record that couldn't be read at launch (a launch before the first unlock) is read again once it
  can be, and its unknown boluses then show and block as usual. "I checked the pump" confirms only the
  boluses you were shown, and the "can't read" banner has its own "I checked the pump" for a record that
  stays unreadable.
- A pump history record from before a bolus was accepted no longer settles that bolus.
- Cancelling no longer says a bolus "may have finished" when the pump refused to cancel a bolus that had
  already ended while another went on, and a bolus you confirmed on the pump is no longer cancelled by its
  old ID.
- A dose stopped before it was sent to the pump no longer makes the same dose look like a duplicate.
- A bolus you confirmed on the pump is no longer searched for in the pump's history after every
  connection: history the phone already holds settles it first, and the pump is searched a few times at
  most.
- A history search asked for while another runs is no longer dropped, a history page cut short no longer
  ends a search early, and a gap in what arrived never counts as proof a bolus didn't happen.
- A history sync the pump answered with no records no longer counts as synced: it's tried again a few times,
  then left for the next routine sync.
- A dose whose pump bolus limits couldn't be checked (the calculator snapshot couldn't be read again for
  it) now asks you to go on knowing that, on the phone, the Live Activity and the watch, instead of going
  without a word. It's its own question: going on past the max hourly bolus doesn't answer it.
- A CGM reading dated ahead of the phone's clock, from the pump or a backup CGM, no longer stays current
  longer than it should: it ages from when it arrived when that was earlier. One backup reading dated far in
  the future no longer hides the readings after it, nor holds off the urgent-low alarm.
- A dose is recorded with the reading it was corrected from when the reading moved without changing the
  dose.
- A phone clock set while a dose's pump reads wait no longer lets a reading from before them count as read
  for the dose.
- The calculator snapshot is read once after each new CGM reading, so the reading a correction comes from
  is the new one within seconds rather than up to a minute later.
- After a bolus from the phone, the bolus screen is ready for the next one, without a relaunch, and no
  longer fills in a correction on its own; a result that needs attention stays until you tap OK.
- On the Live Activity, Cancel can be tapped again after a cancel the pump didn't confirm, the next bolus
  shows Cancel instead of a stuck "Cancelling", a second tap joins the cancel already going instead of
  starting another, and a cancel's retry never stops a newer bolus.
- The Live Activity no longer stays on "Delivering…" after a short bolus has finished.
- With the app suspended, the Lock Screen marks active insulin, reservoir and the pump link stale on time,
  even when glucose was already stale.
- The G7 grace time left stays right after the phone's clock is set, and is asked for again when its read
  is lost or the link drops.
- A pump notice no longer asks again for a read that is resting after the pump left it unanswered, nor for
  a routine bolus status while a bolus is being followed.
- faBolus no longer sends UserInteraction when the bolus screen opens to a pump suspected of rejecting it,
  whose rejection can drop the link just before a dose.
- Clearing a pump alert from its notification waits for this connection's alert read, not the list the last
  connection left.
- A backup CGM paused after repeated restarts starts again once the pause ends while the app runs, CGM
  settings shows until when it's paused, picking it again there doesn't restart it early, and it no longer
  starts twice when the app opens just as its pause ends.
- A lost alert-state file no longer leaves old notifications showing, and one that can't be read yet (before
  the first unlock) is never overwritten: it's read once it can be, and what happened meanwhile is applied
  to it at the times it happened, so nothing is posted twice.
- A watch bolus whose request id was already used now shows what happened to that dose, or "Outcome
  unknown" with what to check when its record can't be read, never "Not delivered" for one that may have
  gone in; a watch request while the bolus record can't be read is answered the same way, and none of these
  posts a "Remote bolus refused" notification or records anything.
- A damaged copy of a watch bolus request no longer reports "Not delivered" while a good copy of the same
  request is delivered; a good copy that arrives while the damaged one is being answered is delivered once.
- After the phone relaunches, a watch waiting on a bolus gets its outcome at once instead of showing it
  pending while the pump is read.
- Bolus answers no longer wait behind a send stuck from before the phone slept, or from an earlier watch
  connection.
- Settings lists you arrange (the Live Activity's fields, the watch's screens and details rows, the
  complications): adding a hidden item could leave its row in "Shown" without controls, and each tap on it
  added the item again. Each item now shows once, and a list saved with repeats reads back with each once.

## [0.4.0] — 2026-11-01

A new app, rebuilt from the ground up. It keeps the earlier app's bundle ID but none of its data. The
last build of the earlier app is tagged `v1-final`.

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

## [0.3.0] — 2026-08-19

A tagged build of the earlier app.

## [0.1.0] — 2026-07-20

The first tagged build of the earlier app.

[Unreleased]: https://github.com/faBolus-app/faBolus/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/faBolus-app/faBolus/compare/v1-final...v0.4.0
[0.3.0]: https://github.com/faBolus-app/faBolus/releases/tag/v0.3.0
[0.1.0]: https://github.com/faBolus-app/faBolus/releases/tag/v0.1.0
