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
