# Delete data and reset

Both are in **Settings → Help & data → Delete data**.

## Delete history on this phone

Deletes the glucose, bolus and carb history, the pump's events, the copy of the pump's whole log and the log kept for
diagnostics. Your pump pairing, CGM account and settings
are kept. The pump's own history is untouched, and faBolus reads it again on the next sync. What was sent to
[Nightscout](../setup/nightscout.md) stays there.

## Forget the pump and delete data {#full-reset}

Deletes the history, forgets the pump, removes the Dexcom Share account, from an Apple Watch that was lent it too, and
the Nightscout connection, and turns [automatic backup](backup.md) off. Your settings are kept, and so are the backups
already saved. To use the pump again, you pair with a new code. On a Mobi, faBolus first warns that pairing it again
needs its charging pad (see [Pair a Mobi](../setup/pairing.md#pair-a-mobi)).

## When they're refused

Neither runs while a bolus is delivering or its outcome is unknown. The record of that bolus is never
deleted, because it's what keeps an unknown outcome from being forgotten. Settle it first (see
[Bolus and cancel](bolus.md#if-the-outcome-is-unknown)).

## Removing the app

If you delete faBolus and install it again, it starts fresh on its first launch, and you pair the pump
again with a new code. A [backup](backup.md) brings your settings back.
