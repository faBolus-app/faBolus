# Hue lights

faBolus can color Philips Hue lights from your glucose and from the alerts the phone is showing. It's
informational only. It never replaces the app's or the pump's own alerts, and a bridge that can't be
reached changes nothing else in the app.

## Pair the bridge

1. Open Settings → Hue lights and tap **Find bridges**. iOS asks for Local Network access the first time;
   allow it. You can also type the bridge's IP address.
2. Press the round link button on the bridge, then tap the bridge (or **Pair**) within 30 seconds.
3. Choose the rooms, zones or single lights faBolus may color.

The bridge's key is kept in the Keychain. faBolus trusts the certificate the bridge shows when you pair
and refuses any other later. If the bridge's certificate changes (a bridge replaced or reset, or
possibly a firmware update), the status says so and you pair again.

## Modes

| | What the lights do |
| --- | --- |
| Day: Off | faBolus leaves them alone. |
| Day: Glucose color | The current glucose band's color, at the brightness you set. |
| Day: Alerts only | As you left them until an alert, then its color, then back as they were. |
| Night: Glucose color | The band's color at the faintest brightness each bulb holds. |
| Night: Alerts only | As you left them (usually off) until an alert, then its color at the faintest brightness. |

Night is on while **Night now** is on, or while a Focus asks for it. To use a Focus, turn on **Night
during a Focus**, then in iOS Settings → Focus → (your Focus, such as Sleep) → Add Filter → faBolus, turn
on **Hue night lights**.

## Glucose colors

Below 54 mg/dL deep red, 54–69 red, 70–180 green (or white, if you choose), 181–250 yellow, above 250
orange: the app's own bands and colors. A reading older than the stale window under Settings → Freshness,
counted from when it was measured, never shows its color. The lights show dim white or turn off instead,
as you choose.

## Alert colors

When several alerts show at once, the highest on this list that's turned on wins. Each group's color can
be changed or turned off.

| Group | Default | Covers |
| --- | --- | --- |
| Low glucose | Red | The pump's CGM Fixed low and Low glucose, Control-IQ low, the backup CGM's urgent low |
| Pump alarm or malfunction | Magenta | Every pump alarm and malfunction |
| High glucose | Orange | The pump's CGM High glucose, Control-IQ high |
| Low pump battery or insulin | Blue | The pump's Low power and Low insulin alerts |
| Bolus result or pump disconnected | Purple | An unknown bolus result; the pump out of reach |
| Every other alert | Off | Reminders and everything else |

The lights follow the alerts the phone shows, so a notification you turned off under Settings →
Notifications doesn't light them either.

## When faBolus lets go

When an alert clears, a mode turns off, or you remove a light, each light goes back to what it was
before faBolus first colored it: on or off, its brightness, and its color or white. This survives a
relaunch. Forgetting the bridge puts the lights back first, if the bridge can be reached.

## What isn't confirmed yet

Philips' developer pages need a login, so the API details came from the community's CLIP v2 spec
(openhue) and Apple's documentation, and need a real bridge to confirm:

- Brightness 0 gives the lowest level a bulb holds, not off.
- The link button window is about 30 seconds.
- The command limits: about ten light commands a second and one room or zone command a second.
- The bridge's certificate stays the same across firmware updates.
