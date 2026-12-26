# History

The **History** tab is the pump's history, read from the pump and kept on the phone: boluses, carbs,
glucose entries, basal and temporary rate changes, mode changes, cartridge events, alarms, alerts and
reminders, sensor sessions and calibrations, Control-IQ auto-corrections, and doses the pump couldn't deliver.

<figure class="cx2-shot phone" markdown="span">
  ![History](../assets/screenshots/logbook.png)
  <figcaption>Events by day, newest first</figcaption>
</figure>

- Events are grouped by day, newest first. The filter button at the top right shows one kind of event, or everything about the CGM.
- While connected, faBolus checks the pump for new history every minute, and after each bolus, basal change, BG entry
  and CGM reading. Pulling down on the list, or **Pump → Pump details → Sync history now**, checks at once.
- On a Mobi, faBolus adds entries of its own for the pump clock changes it makes and for what it does when a Focus or a
  Shortcut asks; what you change from the phone otherwise shows as the pump records it.
- History survives restarts. It's emptied when you forget the pump, pair a new one, or delete the
  history in [Delete data](erase.md).

Two Control-IQ entries appear under the pump's own names: **Control-IQ auto-bolus rejected**, with no
reason given by the pump, and **Correction declined**, which is you declining the pump calculator's
correction.

## Export the pump's settings and profiles

**Settings → Help & data → Export settings and profiles** makes a text file of the pump's profiles, limits, Control-IQ
settings, alerts, reminders and sounds, each with when the pump last said so. From a Mobi, faBolus reads them first. A t:slim X2
gives fewer. What hasn't been read is listed at the end of the file. It's for reading: to restore the settings later, make a
[backup](backup.md).

## Keep the pump's whole log

faBolus normally keeps only the last days of history, and only what it can show. To keep everything the pump sends, turn on **Keep the
pump's whole log** in **Settings → Help & data**. Every record is then kept on your iPhone as the pump wrote it.

- Turning it on reads the pump's whole log again, newest first, back to its oldest record. That can take hours. It goes on
  by itself while the pump is connected, and the page says so until it's done.
- That first read uses more of the pump's battery, so charge the pump first. It stops at 20% and goes on above 30%, and waits during a bolus. After
  it, keeping the log adds almost nothing to what faBolus reads anyway.
- **Export the pump's log** makes a CSV file with one line for each record: the pump's serial number, the record's number,
  type and name, the pump's clock, and the record itself in hexadecimal. The clock is the pump's own local time.
- The copy stays until you [delete the history](erase.md), which also turns the switch off. Turning the switch off yourself adds nothing more to it and deletes
  nothing.
- If the pump doesn't send some records, faBolus asks again. If they still don't come, the page says so and offers to read the
  log again.
- It isn't sent anywhere. The exported file is health data, and can hold your Dexcom transmitter's ID or your G7's pairing code:
  share it only with people you trust. faBolus deletes its own copy of the file when you export again or it next starts.
