# Back up and restore

faBolus can keep a copy of its own settings and your pump's, so you can set up a new iPhone, a new pump, or both. It's in
**Settings → Help & data → Backup & restore**.

!!! danger "Restoring to a pump hasn't been tested on a real one"
    Restoring changes your profiles, limits and other therapy settings. It has only been tested against a simulated
    pump. Check every value on the page before you confirm it, and check the pump's settings afterwards.

## Automatic backup

Choose **Turn on automatic backup**, where to save, and whether to encrypt it. From then on faBolus saves a backup by itself
when a setting changes, while the app is open. Each day has a file of its own, and faBolus never deletes one.

Where it can save depends on the Apple account the app was [built with](../build/apple-developer.md):

| Account | Where |
| --- | --- |
| Paid | **iCloud Drive**, in a folder named faBolus. On a new iPhone with the same Apple account, faBolus lists the backups it finds there. Or a folder you choose. |
| Free | A folder you choose. Pick one in iCloud Drive to have the backups on a new iPhone. |

The folder has to be in iCloud Drive or on your iPhone: the Files app usually doesn't let an app keep a folder in Dropbox or
Google Drive. One on your iPhone is lost with the iPhone.

If a backup can't be saved, the page says why, and **Help & data** shows **Needs attention**.

## Save a file yourself

**Save a backup file** makes one now and lets you put it in any app the Files app shows, Dropbox and Google Drive among them.

## Who can read a backup

A backup is health data: your profiles, limits, alerts and reminders. **Encrypt with a passphrase** is on to start with.

- **Encrypted**, it can only be read with the passphrase. You need that on a new iPhone, and nobody can recover it, so write
  it down.
- **Not encrypted**, anyone who gets the file can read it, and that includes anyone who gets into your iCloud, Dropbox or
  Google account.

## What's in it

| | Saved | Restored |
| --- | --- | --- |
| faBolus's settings: bolus entry, display, watch, Live Activity, alerts, bedtime check, Hue colors, which backup CGM | Yes | Yes |
| Who can bolus: the watch, an Apple Watch and its passcode check, the Lock Screen, the largest bolus from other devices, view only | Yes | Yes. Each is listed first. |
| Which Macs can bolus | Yes | Only for a Mac still paired with this iPhone the same way |
| Whether a Focus or a Shortcut may set Exercise, Sleep or the pump's sounds | Yes | Yes. Each is listed first. |
| What is sent to Nightscout | Only how many were on | No. Connect again, then choose. |
| Quiet now, the copy of the pump's log, history | No | No |

The pump's settings depend on the pump:

| Setting | Mobi | t:slim X2 |
| --- | --- | --- |
| Active profile | Saved and restored | Saved. Enter it on the pump. |
| Other profiles | Saved and restored | faBolus can't read them |
| Max bolus and basal limit | Saved and restored | Saved. Enter them on the pump. |
| Control-IQ, weight, total daily insulin | Saved and restored | Saved. Enter them on the pump. |
| Sleep schedules | Saved. The first two are restored. | Saved. Enter them on the pump. |
| Low insulin and Auto-Off | Saved and restored | Saved. Enter them on the pump. |
| Glucose alerts, reminders, sounds, snooze, button bolus | Saved and restored | faBolus can't read them |
| Clock, sensor, transmitter, cartridge, temp rate, button and tubing sounds | Not saved | Not saved |
| Display, security PIN and language | None | Not saved |

If the pump hasn't been read, the page says what is missing before you save. If it can't be read now, the backup has what the
pump last said, and both that page and the restore pages say when that was. For a backup with today's values, have the pump
connected and no bolus running.

Two profiles with the same name can't be told apart, so faBolus makes no backup until you rename one of them, and says so.

**Never in a backup:** pairings, passwords, access tokens, your pump's serial number, transmitter IDs, sensor codes, and the
record of your boluses. On a new iPhone you pair and sign in again, and faBolus lists what.

## Restore

Choose a backup under **Restore**, and enter its passphrase if it has one. faBolus opens it whole or not at all: one that is
damaged, or made by a newer faBolus, changes nothing.

### A new iPhone, the same pump

1. On the first screen, choose **Restore from a backup**, or open it later from **Help & data**.
2. Look at what changes, then **Restore faBolus's settings**.
3. [Pair your pump](../setup/pairing.md). It kept its own settings, so there is nothing to restore to it. A Mobi needs its
   charging pad.
4. Set up what is listed under **Set up again**.

Unpair the old iPhone, or turn off its Bluetooth, before you pair the new one.

### A new pump, the same iPhone

1. Pair the new pump.
2. Open the last backup from the old pump. Go by its date: after you pair, automatic backups hold the new pump's settings.
3. Under **The pump's settings**, choose **Keep them to compare with your pump**, then **Compare with your pump**.

### Both new

Restore faBolus's settings first and keep the pump's. They wait on the iPhone until you pair the new pump, then open from
**Backup & restore**.

### How the pump's settings are restored

Each group, such as a profile or the limits, has its own page with the backup's values beside what the pump has now. Nothing
is written until you choose **Write to the pump** there and confirm.

- faBolus writes one setting at a time and reads it back before the next.
- It stops at once if the pump refuses, doesn't answer, reports something else, or goes out of reach, and says how far it
  got. Anything already written stays.
- It writes nothing while a bolus is under way or its outcome isn't known, in view only, or once you leave the app.
- A profile with the same name is changed in place. If it's the active one, your basal changes as each time segment is
  written. Making another profile active is a step of its own.
- Profiles on the pump that aren't in the backup stay.
- A new pump may have no profile yet. It may start the first one's basal as soon as faBolus writes it, before the rest of its
  time segments are there, so restore the profile you use first.
- Some groups wait for another. A profile with a basal over the pump's limit needs the limits first.
- While Control-IQ is on, it fixes the target, the insulin duration and carbs. To restore a profile that differs, turn it off
  first.

On a t:slim X2 the page shows both values, and you change them on the pump. For alerts, reminders and sounds, which faBolus
can't read there, it shows the backup's values alone.

## Delete what faBolus keeps

**Forget the pump and delete data** turns automatic backup off and deletes the pump settings faBolus kept on the iPhone. The
backup files are yours: delete them in the Files app.
