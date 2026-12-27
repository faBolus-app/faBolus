# Phone↔remote protocol, version 2

The contract between the faBolus phone app and a remote (the Garmin watch app and the Mac app). It doesn't
depend on Connect IQ: a message is a JSON-shaped object that any transport can carry, and authentication belongs to the transport.

The files here are the contract:

- `schema.json`: every message, as JSON Schema.
- `fixtures/`: golden messages, at least one per kind. Swift writes them
  (`RemoteProtocol.GoldenFixtures`, checked by `GoldenFixtureTests`); a remote's tests decode the
  phone's and produce the remote's exactly.
- `bolus_oracle_fixtures.jsonl`: the bolus calculator rows both calculators are tested against.
- `extended_oracle_fixtures.jsonl`: the extended bolus rows (faBolusCore `ExtendedBolus`): for a dose and its
  food's share in milliunits, Control-IQ off or not read, and each now share, whether an extended bolus is
  offered, the split, and the shortest and longest duration for its later part. A remote's split must equal
  the phone's exactly.
- `shared_constants.json`: values a remote keeps its own copy of and never receives: the glucose colour bands
  (faBolusCore `GlucoseThresholds`) and the glucose range the calculator corrects from (`CalculatorGlucose`).
  The phone's tests and the remote's both check their copy against it.

A remote vendors these files from a pinned faBolus commit. faBolusGarmin keeps them in `contract/` with the
commit in `contract/PIN`; `scripts/sync-contract.sh` updates them and its CI checks them against the pin.

## Envelope

```json
{ "version": 2, "kind": "status", "payload": { } }
```

Each kind has its own payload, so no field changes meaning with the kind. No kind name is shared with
version 1, so neither version can take the other's message for one of its own.

- A message whose `version` is 1 (or that has no `version` and a version 1 kind) is from the old app. The
  phone answers each one once, in version 1's form, so the old watch shows "Update watch app" and stops
  offering a bolus. Its `cancelBolus` is also acted on, because a cancel is never gated; nothing else from
  version 1 is. The watch shows "Update faBolus on the phone" and sends nothing back.
- A message with a higher version gets one `incompatible` reply. The watch shows "Update the watch app".
- A version 2 message that doesn't read is dropped and counted. A bolus request that doesn't read is
  answered as not delivered.

## Numbers

There are no floating-point numbers. Insulin is in milliunits (`mU`), the carb ratio in milligrams per
unit (`carbRatioMg`, 7.5 g/U is 7500), glucose in mg/dL, carbs in grams, times in epoch seconds. The
watch's 32-bit `Float` would otherwise change a dose in transit. A float where an integer belongs is
refused.

## Phone to remote

| Kind | When | Payload |
|---|---|---|
| `status` | on every change, as the answer to a poll, when the remote connects | live values, the bolus gate, the alerts |
| `config` | in full when the remote connects, on any change, and when a poll names another revision | the remote's preferences |
| `history` | only when a poll asks | glucose points, oldest first, at most 144: the whole chart, or only what the remote missed |
| `bolusOutcome` | on every move of a request, and when a poll names it | where the request stands |
| `dismissResult` | in answer to a dismiss | the pump's answer |
| `incompatible` | in answer to a message of another version | the version it sent |
| `unknownReview` | in answer to a `reviewUnknown` | the unknown outcomes beside the pump's last bolus and IOB, read just now, or why there's none |
| `clearUnknownResult` | in answer to a `clearUnknown` | whether the block was cleared |

### `history`

| Field | Meaning |
|---|---|
| `sentAt` | when the phone built it |
| `base` | the first point's time; `sentAt` when there is none |
| `points` | one number each: the seconds after `base` times 1024, plus the reading in mg/dL (0 to 1000), the times rising |
| `after` | the poll's `historyAfter`: the points are only those after it, to go beside what the remote holds. Absent, the points are the whole chart and replace it. The phone sends the whole chart when what was missed doesn't fit |

### `status`

It names no request: a remote takes any status. Each value carries `at`, when it was measured by the
phone's clock. A remote judges a value's age as `sentAt - at` plus the time since the status arrived, so the
two clocks needn't agree. A value that hasn't been read, or whose time can't be trusted, is absent.

| Field | Meaning |
|---|---|
| `sentAt` | when the phone built it |
| `configRevision` | the revision of the phone's config; a remote holding another polls for it |
| `pumpLink` | `disconnected`, `scanning`, `connecting`, `authenticating`, `connected` |
| `glucose` | `mgdl`, `trend` (`flat`, `up`, `upup`, `up45`, `down`, `downdown`, `down45`; absent when none), `backup` (from the backup CGM), `caution` (why the pump says not to correct a dose from it: `low`, `high`, `sensor`, `checkbg`, `autofilloff`, `notread`, `notreported` (a pump with no screen never reports its CGM's state, so its reading never corrects); absent when it may; the remote then doses carbs only, with no question), `at` |
| `iob`, `reservoir`, `lastBolus` | `mU`, `at` (`lastBolus.at` is when it was given); on `reservoir` also `fullMU` (the cartridge's size, for drawing its level; absent where the pump model's isn't known, and a remote then draws none) and `low` (the pump says it is low; absent is false. Empty is `mU` 0) |
| `battery` | `percent`, `charging` (absent when unknown), `at` |
| `basal` | `suspended`, `mUPerHour` when not suspended, `at`; `tempRate` true for a temp rate set on the pump, with `tempPercent` (0 to 250) once read; `basalIQ` true while Basal-IQ has stopped basal for a predicted low (then `suspended` is false and `mUPerHour` 0, since a bolus still goes). A remote that doesn't know these keys shows the rate. |
| `calculator` | `carbRatioMg`, `isf`, `target`, `maxBolusMU`, `carbsOff` (carbs are off on the pump: the food entry is insulin units, and `carbRatioMg` is 0; absent is false), `at` |
| `controlIQ` | `enabled`, `activity` (`normal`, `sleep`, `exercise`), `at` |
| `maxBasal` | `mUPerHour`, `at` |
| `cgmSession` | `startedAt` and `lastCalibrationAt` (epoch seconds, each absent when the pump reports it unset), `endsAt` (when the session ends, absent where the phone shows no time left), `at`; sent only while a CGM session runs |
| `lastAutoCorrection` | `at`: when Control-IQ last gave an automatic correction bolus, from the pump's history; absent when none is known |
| `bolus` | `canBolus`; `blockReason` when it's false; `active` (the bolus the pump is delivering, from any surface: `requestedMU` (every unit, an extended bolus's later part too), `deliveredMU`, `startedAt`, and for an extended bolus `extended`: `laterMU`, `durationSec`; it stays while only the later part runs, for hours, and its Cancel stays offered); `remoteLimitMU` when set; `extended` (the pump takes an extended bolus from this remote: `longestSec`, the longest duration its Control-IQ state allows, and `stepMU`, its bolus step; absent: it doesn't, one is being delivered, or the phone doesn't read a request's `extended`); `reviewUnknown` (true when `blockReason` is `outcomeUnknown` on a pump with no screen of its own: the remote may review it and clear its block; absent is false); `laterPart` (an extended bolus's later part running beside the bolus in `active`: `laterMU`, `durationSec`, `startedAt`; a Cancel stops `active` first, then this; whether a bolus may start meanwhile is `canBolus`, as always) |
| `pumpScreen` | false when the pump has no screen of its own (its display is the phone): the remote's own words never send the user to the pump to check, clear or stop anything, and point to faBolus on the phone instead; absent when it has one or isn't identified |
| `alerts` | what the phone holds and has announced, most severe first: `id`, `title`, `body`, `severity` (`info`, `warning`, `critical`), `intent` (`quiet`, `alert`: shown, with or without vibration), `dismissable` (the remote may offer to clear it on the pump: true only once this pump is known to act on a remote clear, so a remote never makes the first try), `actions` (what the remote may offer on it, answered with `alertAction`: `bolus`, `dismiss`, `acknowledge`; absent is none; the missed-meal alert offers `bolus` and `dismiss`, and an alert repeating until acknowledged offers `acknowledge`: the remote answers it with `dismiss` when `dismissable`, which acknowledges it too, else with `acknowledge`, and leaves the alert's screen only once the user has, except that a remote never puts it in front of a bolus's Cancel: while a bolus goes or may start, or over the bolus screens, it may be closed with nothing sent, and the alert stays repeating on the phone), `prefillCarbs` or `prefillFoodMU` (with `bolus` offered and pre-fill turned on in the phone's settings: what the remote's bolus entry starts with, grams, or the food's insulin with carbs off; absent is an empty entry) |

`blockReason` is one of `pumpNotConnected`, `bolusInProgress`, `cartridgeNotReady`, `readOnly`,
`watchBolusOff`, `pumpCannotBolus`, `outcomeUnknown`, `deliveryLocked`, `remoteBolusNotOffered` (this build
boluses the pump from the phone only). A remote shows a reason it doesn't
know generically. A cancel is never blocked.

### `config`

| Field | Meaning |
|---|---|
| `revision` | 16 hex digits of the SHA-256 of the rest of the config's canonical JSON: equal revisions are equal configs, so there's no counter to compare |
| `bolus` | `enabled` (bolusing from this remote), `readOnly` (remotes read-only), `defaultMode` (`carbs`, `units`), `unitsStepMU`, `carbStepG`, `autoAcceptCorrection` (the calculator's correction question is answered yes for the user, so the remote doesn't ask it and doses with the correction; absent: false, and the remote asks), `muteOneWayNotice` (the remote doesn't say when the phone can't hear it, nor hold its bolus button for it; absent: false, and it does), `checkWearer` (the remote makes sure of its user before each bolus request, as an Apple Watch does with its passcode; a remote that can't ignores it; absent: false), `oddCarbs` (Tia mode: `down` or `up`, how an even carb amount is made odd; the remote dials only zero or odd grams, and the phone refuses an even amount; absent: off), `afterSend` (`clock`: once a request is sent the remote goes to its clock screen, while that is one of `screens.order` and `clock.bolus` names a place, so the bolus's progress still shows; absent, or one the remote doesn't know: to the screen with the bolus button) |
| `screens` | `order`, `default` (`glance`, `glucose`, `clock`, `bolusonly`, `alerts`, `history`, `details`) |
| `details` | rows in order: `iob`, `reservoir`, `battery`, `cgm`, `lastBolus`, `carbRatio`, `isf`, `target`, `maxBolus`, `maxBasal`, `autoCorrection` (left out while none is known), `sensorStarted` and `lastCalibration` (each left out while its time is unknown) |
| `detailRows` | the whole list, in place of `details`: the same rows and `alerts` (how many are open) and `version` (the remote app's own), each shown only when listed; it may be empty. Absent: `details`, then `alerts` and `version`, as a remote from before this field shows them |
| `clock` | the clock screen's places, drawn by the remote's own app (not `complication`, which other watch faces show). `places`: what each of `top`, `topLeft`, `topRight`, `left`, `right`, `bottomLeft`, `bottomRight` and `bottom` shows, as `show` (a value of the status or one the remote measures itself; `schema.json` lists them) and `style` (`icon`, `value`, `both`, `plain`: both with no circle, `bareIcon`: the icon alone, larger, with no circle, or `line`: the value in one line of larger text with no circle, for `top` with `analog`; a remote draws it elsewhere as `plain`, and one that doesn't know it draws `both`); a place not named is empty. `reservoirFullMU`: the amount the reservoir's circle is full at, ahead of the status's `fullMU`. `plainColors`: icons and circles in one colour, warnings aside; absent is false. `settingsMinutes`: Control-IQ and the CGM session count as current while younger than this. `bolus`: the place that shows a bolus while one is going, and for a while how the remote's own request ended, in place of what it usually shows; only an outcome of `delivered` is drawn as confirmed; absent: nowhere. `analog`: the time as hands on a dial, with every place a circle inside it: `hands` (`sword`, `baton`, `dauphine`, `leaf`, `slim`), `dial` (`marks`, `numbers`, `track`, `diver`, `minimal`, or `none`: no ticks or numbers), `secondHand`, and `glucoseDial` (the glucose as a dial of its own); the last two absent are false, `analog` absent is digital, and a remote draws hands or a dial it doesn't know as `sword` and `marks`. The hands are solid over the reading and the places, so one can hide a digit for a while. Absent: the date at `top` alone, digital. A remote leaves empty a place whose `show` it doesn't know and keeps the rest of the config, so a newer choice never costs the bolus settings. A value past its window, or never read, shows as unknown, with no level |
| `chartHours` | ranges the chart cycles through, from 3, 6, 12, 24 |
| `freshness` | `iobMinutes`, `therapyMinutes`, `pumpStatusMinutes`: IOB, the calculator's settings, and the pump's status values (reservoir, battery, basal) count as current while younger than these, the phone's own windows in whole minutes rounded down; 0 counts nothing as current |
| `complication` | `slots` (up to three of `iob`, `reservoir`, `battery`, `basal`), `labels` (each slot's label names what it shows, as "IOB 1.25"; false shows the value alone) |
| `glucose` | `unit` (`mgdl`, `mmol`), `staleMinutes` (0 marks every reading stale), `hideDelayMinutes` (absent: never hide), `includableMinutes` (a stale reading younger than this may be included in a correction when the user chooses; an older one can't), `plotFloor`, `plotCeiling`, `plotStyle` (`dots`, `line`; absent: `dots`) |

The phone refuses a dose whatever the remote shows, so `bolus.enabled` and `bolus.readOnly` only hide the
button; the status's `bolus.canBolus` says the same at once.

### `bolusOutcome`

`requestId`, `outcome`, `requestedMU`, `deliveredMU` (when the pump has said), `message` (why, for a
refusal or failure), `confirm` (see below), `sentAt`. `outcome` moves only forward:

```text
received ─▶ accepted ─▶ delivering ─▶ delivered / stopped
    │           │            └──────▶ unknown ─▶ delivered / stopped / failed
    │           └─▶ refused / failed / unknown / delivered / stopped
    └─▶ any of those
```

A message that would move a request backwards, or rewrite a settled one, is ignored, so a late or
duplicated message changes nothing. `unknown` means something that could deliver was sent and the phone
lost track; pump history settles it. `failed` means nothing was delivered, for a reason the phone knows.

The phone answers a request it has never seen with nothing, because the message carrying it may still
arrive. A remote stops waiting once the request would be refused as too old.

## Remote to phone

| Kind | Payload |
|---|---|
| `poll` | `configRevision` (absent when the remote has none: first launch or wiped storage), `awaiting` (the request it's waiting on), `history` (it wants the chart), `historyAfter` (it holds the chart up to then and needs only what came after; absent asks for all of it), `freshGlucose`, `appVersion`, `userActed` (true when the user opened the remote's app, tapped it or pressed a button since its last poll, never for staying open or refreshing; absent is false), `noScreenPump` (true: the remote handles a pump with no screen of its own, its words pointing to faBolus and its review and clear of an unknown outcome; absent, such a pump shows `remoteBolusNotOffered`) |
| `bolus` | `requestId`, `sentAt` (when the user confirmed, by the remote's clock), `mode` (`units` with `mU`, or `carbs` with `estimateMU` and either `carbsG` or, with carbs off on the pump, `foodMU`, the insulin for the food), `glucoseMgdl` (the reading the estimate used, or the one the user declined to correct from), `includeStaleGlucose`, `confirmed` (absent when none), `declineCorrection` (absent is false), `extended` (absent: all now; see below), `noScreenPump` (as in `poll`: a request without it is refused with the phone-only words on a pump with no screen, so an older remote never boluses one it can't follow) |
| `cancel` | `requestId`, `bolusRequestId` (when the remote started the bolus) |
| `dismiss` | `requestId`, `alertId` |
| `alertAction` | `requestId`, `alertId`, `action` (`bolus`, `dismiss` or `acknowledge`, one of the alert's `actions`) |
| `reviewUnknown` | `requestId` |
| `clearUnknown` | `requestId`, `reviewId` (the `reviewUnknown` whose review the user saw) |

An `alertAction` has no reply. `bolus` and `dismiss` address the alert: the phone withdraws it from itself and
every remote, and the next status no longer lists it. `acknowledge` stops the alert's repeat and alarm on the
phone; the alert stays listed while it holds, and the next status no longer offers `acknowledge` on it. None
doses: after `bolus` the remote opens its own bolus entry (with the alert's pre-fill, when it carries one), and
the bolus goes through the same confirmation and request as any other.

A `dismiss` of an alert that repeats until acknowledged acknowledges it too. On a pump with no screen of its own
the phone sends the pump its acknowledgement, and answers `cleared` only once the pump's next read no longer
lists the alert.

A bolus request may be sent again with the same `requestId` and `sentAt` until any outcome arrives; the
phone answers a repeat from its ledger and never delivers a request twice. It refuses a request sent more
than two minutes ago. The phone recomputes a `carbs` dose from its own inputs and refuses one that differs
from `estimateMU` by more than 0.10 U, or that corrects from a reading outside 20–600 mg/dL.

A remote asks, as the phone does, whether to correct from a reading of 70 mg/dL or more when correcting
changes the dose ("Add a correction?" above the target, "Reduce the bolus?" below it). If the user chooses
carbs only, the request carries `declineCorrection` with that reading as `glucoseMgdl`, and the phone
composes it with no correction. The answer holds for that reading only: if the phone's reading is another
one, or under 70 mg/dL (where the reduction always applies), the phone corrects from its reading, and if
that changes the dose at all the request is refused as changed, so the remote asks again.

With carbs off on the pump (`calculator.carbsOff`), a remote takes the food entry as insulin units, and
sends it as `foodMU`; the calculator corrects and asks as with carbs, and no carbs go
with the bolus. A request whose entry is of the other kind (grams with carbs off, or units with carbs on)
is refused, so the user enters it again.

### Confirming on the remote

Before a dose goes, the phone may need the user to confirm something about the pump:

| Token | When |
|---|---|
| `tooManyBoluses` | the pump says too many boluses were asked for in a short time, so it may not track IOB or its hourly limit |
| `maxHourlyBolus` | the dose and the last hour's boluses come to more than 1.5 × the pump's max bolus (in whole units) |
| `bolusLimitsNotChecked` | the pump's calculator snapshot couldn't be read for this dose, so the last hour's boluses and the too-many-boluses flags aren't known and neither check above can be made; never answered by `maxHourlyBolus` |
| `lowInsulin` | the dose is more than the insulin left, or under 2 U is left |

A request without them is answered `failed`, with a `message` saying what to confirm and `confirm` naming
every one this dose needs. The remote shows the message and offers to deliver the dose (the message
doesn't repeat it); if the user does, it sends
the same dose as a new request (a new `requestId` and `sentAt`) with `confirmed` naming them. The phone
composes that request afresh and delivers it only when `confirmed` covers what the dose needs then;
otherwise it answers with `confirm` again. Each token appears at most once, and `confirm` only on a
request that wasn't delivered (`failed` or `refused`).

### An extended bolus

Only where the status offers one (`bolus.extended`), a remote may spread the food's insulin: part now, with
the whole correction, and the rest over a duration, as the phone's review offers it. The
food's share is the dose less the calculator's correction (a dose the user dialed in units is all food). The
remote shows the choice (the share now, in steps of 10 %, and the duration, in steps of 15 minutes, both from
`extended_oracle_fixtures.jsonl`'s rules), then the split for a second look, and sends the split the user
confirmed: `extended` with `nowPercent`, `durationSec`, `nowMU` and `laterMU`. The phone composes the dose
afresh, splits it by the same rules from its own reads, and refuses (`failed`, with the phone's split in the
message) any split other than the one confirmed, so the remote shows the new one. A phone that doesn't read
`extended` never offers it, so it is never sent one.

### An unknown outcome on a pump with no screen

A pump with no screen of its own can't be checked for a bolus whose outcome is unknown, so its block is
cleared from an app, beside the pump's last bolus and IOB read just now. Where the status says
`bolus.reviewUnknown`, a remote may send `reviewUnknown`. The phone reads the pump and answers `unknownReview`:
`readAt`, `outcomes` (each unknown outcome: `mU` asked for, `at` when it became unknown, oldest first, at most
8), `lastBolus` (the pump's last finished bolus: `mU`, `deliveredMU`, `at`; absent when it reports none),
`lastExtended` (the pump's last finished extended bolus's later part, the same fields, `at` when it ended;
absent when none was read) and `iobMU`; or `problem`: `checkOnPump` (the pump has its own screen),
`nothingToReview`, `pumpNotRead`, `reviewOnPhone` (more than a remote lists), or `bolusRunning` (the pump names
one of them as still running: nothing is cleared until it ends, and the remote offers Cancel, never gated). A repeat of the request gets the same answer, never a new read.

If the user clears it, the remote sends `clearUnknown` naming that review. The phone clears only the outcomes
the review listed, and only while its read is at most two minutes old, as the phone's own review does; each
stays unknown, for the pump's records to settle later. It answers `clearUnknownResult`: `cleared`, `stale` (the
read is too old, or the phone no longer holds the review, as after a relaunch: review again), or `refused` (a
remote that may not bolus, or a pump with its own screen).
