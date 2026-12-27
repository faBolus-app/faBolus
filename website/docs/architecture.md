# How it works

A plain-language picture of who talks to whom. The developer version is
[docs/ARCHITECTURE.md](https://github.com/faBolus-app/faBolus/blob/main/docs/ARCHITECTURE.md).

## The phone owns the pump

```mermaid
flowchart LR
  pump["t:slim X2 or Mobi"] <-- "Bluetooth, signed for a bolus" --> phone["faBolus on the iPhone"]
  phone -- "status" --> watch["Garmin Venu 3S"]
  watch -- "bolus request, cancel, clear" --> phone
  phone -- "status" --> applewatch["Apple Watch"]
  applewatch -- "bolus request, cancel, clear" --> phone
  phone -- "what to show" --> widgets["Widgets and Live Activity"]
  phone -- "status" --> mac["Mac menu bar app"]
  mac -- "bolus request, cancel" --> phone
  phone -- "pump records, if you turn it on" --> nightscout["Your Nightscout site"]
  cgm["Dexcom Share, G6 or G7 (optional backup)"] --> phone
```

- **The iPhone is the only thing that talks to the pump.** It keeps the Bluetooth link up, reads the
  pump's status, and is the only place a bolus is sent from.
- **A watch is a remote.** It shows what the phone sends it and asks the phone to bolus, cancel or
  clear an alert. The phone checks every request before anything reaches the pump. Garmin's own
  Garmin Connect app carries the messages between a Garmin and the phone; iOS carries an Apple Watch's.
- **A Mac you pair is a remote too**, and you can pair several. Its menu bar app talks to the iPhone over
  Bluetooth, encrypted, and asks it to bolus, when you allow that, cancel or answer an alert. See
  [Mac](remotes/mac.md).
- **Siri and Shortcuts read** what faBolus last saved for its widgets. On a Mobi, three Shortcuts actions can
  also start or stop Exercise and Sleep and set the pump's sounds, if you turn that on.
- **Widgets only show.** They display what the app last published, with its age, and open the app when
  tapped. **The Live Activity is a remote** too, when allowed: its buttons ask the phone to bolus, cancel
  or clear an alert, and the phone checks every request as it checks the watch's.
- **A Nightscout site only receives.** If you connect one of your own, the phone sends it a copy of the pump's records, and
  reads what is there only to keep from sending something twice. Nothing on it can reach the pump. See [Nightscout](setup/nightscout.md).

## Where glucose comes from

The pump receives your CGM's readings and faBolus reads them from the pump. If you set up a
[backup CGM](setup/cgm.md), faBolus uses it only while the pump's own reading is old or missing, and
marks where a reading came from.

Every value carries the time it was measured. That's what "1 min ago" means everywhere in the app, and
what decides when a value is too old to show as current.

## Pairing and signing

Pairing with your pump's code (shown on a t:slim's screen, printed inside a Mobi's cartridge area) gives faBolus a key
that only it and your pump share. Every bolus
and cancel is signed with that key, and the pump ignores commands that aren't. The pairing is stored on
the phone, so faBolus reconnects on its own after that.

## Bolus outcomes

faBolus keeps a record of every bolus it sends, on the phone. Each one ends as delivered, stopped
(less than asked was delivered), refused by the pump, or failed. If the link drops at the wrong moment
the outcome is unknown until the pump's history settles it, and until then no new bolus can start.
See [Safety](safety.md#when-an-outcome-is-unknown).

## The three projects

- **faBolus**: the iPhone app, its widgets and Live Activity, the Apple Watch app, the Mac app, and the message format the
  remotes speak.
- **TandemKit**: the library that speaks the pump's protocol. Every message it builds is checked byte for
  byte against pumpX2, the reverse-engineering it's ported from. The app build downloads it for you.
- **faBolusGarmin**: the Garmin watch app. It speaks the same message format and is built separately.
