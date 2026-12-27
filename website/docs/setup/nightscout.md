# Nightscout

faBolus can send a copy of your pump's records to your own [Nightscout](https://nightscout.github.io/) site, so you or
someone you trust can follow them in a browser or another app. Nothing on the site can change your pump or ask for a
bolus, and faBolus never shows the site's glucose or insulin as yours. It reads the site's records only before it
[fills in missed ones](#fill-in-missed-records), to see what is already there.

Everything starts off. This is health data leaving your phone for a server you run, so read
[who can see it](#who-can-see-it) first.

## Set up the site

You need a Nightscout site of your own running **15.0.7 or newer**. An older one can lose a bolus or show it twice, so
faBolus won't connect to it. The site's address must start with `https://`.

### Its settings

Set these where your site keeps its settings, then restart it:

| Setting | Value | Why |
| --- | --- | --- |
| `AUTH_DEFAULT_ROLES` | `denied` | Without it, anyone with the address can read your data. |
| `ENABLE` | add `careportal basal iob pump cage iage sage` | Shows boluses and carbs, basal, active insulin, the pump, and how old the site, insulin and sensor are. Add `xdripjs` too for a **CGM** box, if you turn on **Sensor status**. |
| `BASAL_RENDER` | `default` | Draws the basal line. |
| `PUMP_FIELDS` | `reservoir battery status clock` | What the pump's box lists. |
| `DISABLE` | `treatmentnotify` | Keeps the site's own glucose alarms working. See below. |

**Set `DISABLE` if anyone relies on the site's alarms.** Nightscout mutes its own high and low alarms for 10 minutes after
each new record of insulin, carbs or basal. Control-IQ changes the basal every few minutes, so the site could stay silent
most of the time. If you can't set it, use the alarms of a follower app that raises its own. faBolus checks this each
time you open its Nightscout page, and says so there.

### An access token

Give faBolus an access token that can only add these records. **Never use your API secret**: it can delete everything on
the site.

1. Open your site, sign in with your API secret, and choose **Admin Tools** from the menu.
2. Under **Roles**, tap **Add new Role**. Name it `fabolus` and paste this into **Permissions**:

    ```text
    api:status:read, api:treatments:read, api:treatments:create, api:entries:read, api:entries:create, api:devicestatus:read, api:devicestatus:create, api:profile:read, api:profile:create
    ```

3. Under **Subjects**, tap **Add new Subject**. Name it `faBolus` and enter `fabolus` under **Roles**.
4. Copy its access token from the list. It looks like `fabolus-` and 16 letters and numbers.

## Connect

1. In faBolus, open **Settings → Connected devices → Nightscout**.
2. Enter the address and the token, and tap **Save and check**. faBolus checks the version and each permission, and names
   the one that's missing. It sends no records yet.
3. Turn on what you want sent.

| Switch | What it sends |
| --- | --- |
| **Boluses and carbs** | Each bolus as delivered, Control-IQ's among them, and each carb entry. The later part of an extended bolus is sent when it ends. One that ended short says why. One stopped before any insulin went in isn't sent. |
| **Bolus calculator details** | What each bolus was worked out from: the glucose and carbs entered, active insulin, carb ratio, correction factor and target, the food and correction units, and whether you changed the amount. Nightscout keeps these but doesn't show them. For a bolus sent from faBolus these are what faBolus's calculator used. One dialed in units has no ratio, factor or target, and a Control-IQ bolus has no details. It shows once **Boluses and carbs** is on. |
| **Basal and stops** | The basal the pump delivered, who set each rate (your profile, a temp rate or Control-IQ), and when insulin was stopped and why. |
| **Glucose** | The readings the pump got from a Dexcom sensor, each with the pump's own trend arrow if faBolus was connected when it came in. A reading filled in later has no arrow. A Libre's aren't sent yet. Leave it off if your site already gets glucose another way, or you see two sets of dots. |
| **Backup CGM's glucose** | Your [backup CGM](cgm.md)'s readings, only for times the pump has none, such as while it's out of reach. Each is sent about 3 minutes after it was taken, in case the pump's own still comes. If the pump's comes later, the site keeps the backup's. It shows once **Glucose** is on. |
| **Pump status and changes** | Active insulin, insulin left, battery and whether it's charging, when charging began and ended, whether Control-IQ is on, each new cartridge, tubing fill, site and sensor, and each time the pump's clock was set. The pump's box also names the active profile, and a temp rate while one runs: the profile's rate, the rate set and the minutes left. The sensor in use is sent with its own start, also when you started it in Dexcom's app or before you turned this on. |
| **Fingersticks and calibrations** | Each blood glucose typed into the pump or faBolus, and each CGM calibration. A value the bolus calculator took from the CGM isn't sent as a fingerstick. One you type into faBolus for a bolus goes once the bolus is done, and one typed into another app isn't sent: the pump doesn't tell it from the CGM's. |
| **Exercise and Sleep** | Each time Control-IQ was in Exercise or Sleep, drawn from its start to its end, and whether you or a schedule started Sleep, how long Exercise was set for, each time Control-IQ took over your insulin or let go of it, and each time its own bolus was refused. With each goes what Control-IQ aims for then, as a temporary target: 112.5 to 120 mg/dL in Sleep, and 140 to 160 in Exercise. With **Pump status and changes** on, the pump's box names the one that is on now. |
| **Sensor status** | The sensor's state, such as OK or warming up, when it was started and when it was last calibrated. With **Pump status and changes** on, the pump's box adds the sensor's time left and a G6 transmitter's battery. |
| **Transmitter ID** | A Dexcom G6 transmitter's ID. It can be enough to connect to the transmitter from close by, so leave it off if others can read your site. It shows once **Sensor status** is on, with a G6. |
| **iPhone battery** | How full your iPhone's battery is and whether it's charging, also while the pump is out of reach. iOS can pause faBolus then, if no backup CGM keeps it awake, and the site shows none after 30 minutes. |
| **Pump alarms, alerts and reminders** | Each alarm, alert and reminder of the pump's own, such as an occlusion, low insulin or a site change, with when it was acknowledged or snoozed and when it cleared. The site lists them and never sounds an alarm for one. |
| **Pump's glucose alerts** | The same for the pump's own high, low and sensor alerts. |
| **Active profile** | Your pump's active profile, now and whenever it changes. Nightscout needs it to draw your scheduled basal. |
| **Other settings and profiles** | The maximum bolus and basal, whether Control-IQ is on, the weight and total daily insulin it uses, the sleep schedules, the low-insulin level and Auto-Off. On a Mobi also the profiles you aren't using, the pump's glucose alert levels, reminders, sounds, snooze and button bolus. All of it is kept with the profile, again each time faBolus sees something changed. Nightscout lists the profiles in its **Profile Editor** and doesn't show the settings. It shows once **Active profile** is on. |

Each switch sends from the moment you turn it on. For what came before, use
[Fill in missed records](#fill-in-missed-records).

The pump's box opens when you tap it, and lists what isn't in `PUMP_FIELDS` there. The **CGM** box is one Nightscout made for
xDrip, so it says **Unknown** for what the pump doesn't tell faBolus.

For the other settings and profiles, faBolus asks a Mobi once a day, while faBolus is open on the screen, so a change can show up to a day late. It only reads them. A profile with a value that isn't set is left out.

What Nightscout has no place for, such as when a temp rate was set, isn't sent. [The pump's whole log](../operate/logbook.md#keep-the-pumps-whole-log) has it.

Nightscout keeps the reasons and details without showing most of them. They, the calculator details, alarms and settings are there for a clinic visit: a tool that copies your site's records elsewhere can
read them.

## When it sends

After each time faBolus reads the pump's history, about once a minute while it's connected. The status of the pump, the sensor
and the iPhone goes at most every 5 minutes. If the site or the internet is
out of reach, it waits and catches up, for up to 7 days. The phone keeps 7 days of history instead of one while something
is on.

The basal rate running now is drawn up to 10 minutes ahead, because Nightscout would otherwise show the scheduled rate
as the current one. If the phone loses the pump, the site shows those minutes until faBolus reads the pump again.

A problem with sending shows on this page only. It never raises an alert, and it never delays a bolus, an alert or a read
of the pump.

## Fill in missed records

Your site can lack days: a new site filled before you turned **Pump status and changes** on, or a time offline longer than 7
days. faBolus can read them back from the pump's own log and send them.

1. On the Nightscout page, turn on what you want sent.
2. Tap **Fill in missed records**, choose 1, 7 or 30 days, and tap **Read the pump's log**. You can leave the page.
3. Look at what **Would be sent** and what is **Left out**. Nothing has been sent yet.
4. Tap **Send**. faBolus checks your site once more, then sends what is still missing.

Going far back can take hours and uses more of the pump's battery, so charge the pump first. faBolus reads a little at a
time between its regular reads, stops for a bolus and when the pump's battery is at 20%, and goes on by itself later, also
after you close it.

### What it leaves out

Insulin that shows twice is worse than insulin that is missing, so when faBolus isn't sure, it sends nothing for that time and
says so.

- **Days another source covers.** That is any insulin, carbs or basal this iPhone didn't send: another app, an import, a
  Care Portal entry, or faBolus on another phone. Records less than a day apart count as one stretch, and nothing goes inside
  it or within 10 minutes of it.
- **A day more around them, when they don't match the pump's.** One carb entry typed on the site can leave out the day before
  and after it.
- **Times it can't be certain of.** If records are missing where the pump's clock may have been set, nothing older goes.
- **Part of a long basal rate.** When something on the site cuts one rate in pieces, only one piece can be sent.
- **Another pump's days.** Only the pump paired now can be read. Pairing another stops a fill.

Under a stretch that is left out, faBolus lists the boluses and carbs the pump has and your site seems not to. You can add those
in Nightscout yourself.

Glucose goes only where the site has no reading within about 4 minutes, and without an arrow, because the pump's log has none. A
glucose you typed into faBolus is sent as a fingerstick only if faBolus still knows that you typed it. Sending the same days
again adds nothing, and a bolus the site already has from this iPhone stays as it is.

## Who can see it

Anyone who can open the site sees your insulin and glucose. With `AUTH_DEFAULT_ROLES` set to `denied`, that takes a token
or your API secret. faBolus warns on this page when the site answers without one.

The access token is kept in the iPhone's Keychain. Your pump's serial number is never sent.

## Follower apps

An app such as Nightguard reads your site, not faBolus, and shows only what the site has:

- The age of the infusion site comes from the last time the pump filled a cannula. Nightguard looks back 5 days, and shows
  **0h** when it finds none: after a longer wear, a set with no cannula to fill, or a change from before you turned
  **Pump status and changes** on. [Fill in missed records](#fill-in-missed-records) can send that one, or add one yourself on
  Nightguard's **Care** page.
- Nightguard's **B** is the age of a pump's replaceable battery. A Tandem's is charged instead, so it stays at **0h**.
- The minutes beside a temporary target run to the end of Exercise when you set one. Sleep's end isn't known ahead, so it
  always shows the next few minutes.
- The battery percent beside the glucose is the iPhone's, not the pump's.

## Stop

- **One kind of record**: turn its switch off.
- **All of it**: tap **Disconnect**. faBolus forgets the address and the token.

What was sent stays on the site either way, also when you [delete the history on the phone](../operate/erase.md). Delete
it on the site itself, in **Admin Tools**.

## If it doesn't work

| faBolus says | What to do |
| --- | --- |
| The site runs Nightscout … Update it | Update the site to 15.0.7 or newer. |
| The token's role is missing the permission … | Add it to the role in **Admin Tools**, then save again. |
| The site refused the access token | The token was deleted or mistyped, or its role changed. Tap **Save and check** with a working one. |
| That isn't an access token | Copy it from **Subjects**. The API secret doesn't work here. |
| The site has moved to … | Enter the address it names. |
| This site mutes its own glucose alarms | Set `DISABLE` to `treatmentnotify` on the site and restart it. Then open this page again. |
| Waiting: the pump's clock and this iPhone's don't agree | Set the pump's clock. The profile would be drawn at the wrong hours. |
| The site has records faBolus can't read | Before a fill, faBolus found a dose with no time or an amount that isn't a number. Correct or delete it on the site, then try again. |

If one kind of record stops arriving, such as glucose, export diagnostics (**Settings → Help & data → Export
diagnostics**) and look at the end, under **Events**. Each line for Nightscout says what was sent, what failed and why, and
the time of the pump's newest reading on the phone. It covers the last 14 days.

If the site was connected before you got a new iPhone, connect again on the new one. It starts from then, so nothing shows
twice. A fill on the new one leaves out the old one's days.
