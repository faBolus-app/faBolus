# Home

The app's tabs are **Home**, **Bolus**, [**Pump**](actions.md), [**History**](logbook.md) and
[**Settings**](../customize/settings.md), the same for every pump. The bell at the top of Home opens the list of
[open alerts](alerts.md#open-alerts).

<figure class="cx2-shot phone" markdown="span">
  ![Home](../assets/screenshots/dashboard.png)
  <figcaption>Glucose, a pump alert, the chart, the status tiles and details</figcaption>
</figure>

## From top to bottom

| Part | What it shows |
| --- | --- |
| **Glucose** | The latest glucose with its trend arrow and age, and the pump's link (connected, connecting, disconnected), framed in the glucose band's color. When a backup CGM supplied the reading, it says "via" that source. |
| **Banners** | Only when they need you: no pump paired, why the link stopped, a connection that keeps dropping, a bolus whose outcome is unknown, notifications turned off, insulin stopped, a bolus delivering or just finished, and the pump's open alerts. |
| **Cancel bolus** | While a bolus delivers, here and on the Bolus tab. See [Bolus and cancel](bolus.md#cancel). |
| **Chart** | Glucose over 3, 6, 12 or 24 hours, with a 70–180 mg/dL band, the active insulin line, bolus bars, and the basal rate with suspensions below it. The button beside the hours turns each line on or off. |
| **Status tiles** | By default active insulin, reservoir, pump battery, CGM, basal and Control-IQ. You choose which, and their order. On a Mobi, the basal tile shows a running temp rate, and the Control-IQ tile marks Exercise or Sleep (with a wand when a Focus or a Shortcut started it). |
| **Statistics** | Optional: time in range, average, GMI and variability over the last day. Off by default. |
| **Details** | Folds open and closed. The rows you choose, in your order. By default the sensor's start and last calibration, last bolus, carb ratio, correction factor, target and max bolus. **Sensor time left** is the pump's own for a G7 or a Libre 2. For a G6 it is an estimate, 10 days from when the sensor started. |

Choose tiles, details rows and chart options in
[Settings → Display](../customize/settings.md#display).

## Touch the chart

Touch and drag across the chart to read the time, glucose, active insulin and bolus at that moment. A
value with no sample close to that time shows as "—".

## How old a value is

Every value carries the time it was measured, and the app shows its age.

- **Glucose** older than your stale window (6 minutes unless you change it) is greyed and marked with
  its age. It's never shown as current and never fills a correction. After the hide delay it shows as
  "—".
- **Reservoir, battery, basal and Control-IQ** older than their window (15 minutes by default) show as
  "—".

Set both under [Settings → Display](../customize/settings.md#freshness). The watch, the widgets and
the Live Activity use the same windows.

## Next

- [Bolus and cancel](bolus.md)
- [Alerts and notifications](alerts.md)
- [Settings](../customize/settings.md)
