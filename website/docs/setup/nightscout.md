# Nightscout

faBolus can send a copy of your pump's records to your own [Nightscout](https://nightscout.github.io/) site, so you or
someone you trust can follow them in a browser or another app. It only sends. Nothing on the site can change your pump or
ask for a bolus, and faBolus never shows anything from it.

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
| `ENABLE` | add `careportal basal iob pump cage iage sage` | Shows boluses and carbs, basal, active insulin, the pump, and how old the site, insulin and sensor are. |
| `BASAL_RENDER` | `default` | Draws the basal line. |
| `PUMP_FIELDS` | `reservoir battery status clock` | What the pump's box lists. |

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
| **Boluses and carbs** | Each bolus as delivered, Control-IQ's among them, and each carb entry. The later part of an extended bolus is sent when it ends. |
| **Basal and stops** | The basal the pump delivered, and when insulin was stopped. |
| **Glucose** | The readings the pump got from a Dexcom sensor, each with the pump's own trend arrow if faBolus was connected when it came in. A reading filled in later has no arrow. A Libre's aren't sent yet. Leave it off if your site already gets glucose another way, or you see two sets of dots. |
| **Backup CGM's glucose** | Your [backup CGM](cgm.md)'s readings, only for times the pump has none, such as while it's out of reach. Each is sent about 3 minutes after it was taken, in case the pump's own still comes. If the pump's comes later, the site keeps the backup's. It shows once **Glucose** is on. |
| **Pump status and changes** | Active insulin, insulin left, battery, and each new cartridge, site and sensor. |
| **Fingersticks and calibrations** | Each blood glucose typed into the pump or faBolus, and each CGM calibration. A value the bolus calculator took from the CGM isn't sent as a fingerstick. |
| **Exercise and Sleep** | Each time Control-IQ was in Exercise or Sleep, drawn from its start to its end. |
| **Active profile** | Your pump's active profile, now and whenever it changes. Nightscout needs it to draw your scheduled basal. |

Each switch sends from the moment you turn it on. If the site has nothing from faBolus yet, you can also send the day
before you connected. Don't if another app has already sent the same boluses there: they'd show twice.

## When it sends

After each time faBolus reads the pump's history, about once a minute while it's connected. If the site or the internet is
out of reach, it waits and catches up, for up to 7 days. The phone keeps 7 days of history instead of one while something
is on.

The basal rate running now is drawn up to 10 minutes ahead, because Nightscout would otherwise show the scheduled rate
as the current one. If the phone loses the pump, the site shows those minutes until faBolus reads the pump again.

A problem with sending shows on this page only. It never raises an alert, and it never delays a bolus, an alert or a read
of the pump.

## Who can see it

Anyone who can open the site sees your insulin and glucose. With `AUTH_DEFAULT_ROLES` set to `denied`, that takes a token
or your API secret. faBolus warns on this page when the site answers without one.

The access token is kept in the iPhone's Keychain. Your pump's serial number is never sent.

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
| Waiting: the pump's clock and this iPhone's don't agree | Set the pump's clock. The profile would be drawn at the wrong hours. |

If the site was connected before you got a new iPhone, connect again on the new one. It starts from then, so nothing shows
twice.
