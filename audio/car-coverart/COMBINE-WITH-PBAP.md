# Cover art and car PBAP in one obexd

As of `feat/car-coverart-pbap-history`, this tree builds a single obexd
that keeps BIP cover art, OPP, FTP and MAP, and serves call history
from gnome-calls `records.db` through the stock BlueZ ebook PBAP
backend.

Do not also install `fp5-car-pbap.service`. Only one process can own
`org.bluez.obex`. Use the per-image selector and
`install-obexd-version.sh` to replace `obexd-$VERSION_ID` only.

## What is in the binary

- Cover art: `patches/0001` and `0002` (BIP Imaging Responder, 200×200 JPEG).
- Call history: `patches/0003` plus `pbap/src/phonebook-calls.*`. Contacts
  stay on EDS (`/telecom/pb`). `ich` / `och` / `mch` / `cch` are filled
  from `~/.local/share/calls/records.db` (SQLite `mode=ro`, then
  `immutable=1` if `-shm` is missing). A failed contact pull returns an
  I/O error rather than an empty book. A failed history open is empty
  history, not a crash.

## Build and install

```
sh audio/car-coverart/build.sh
# artifacts in ~/.local/share/fp5-coverart-pbap-staging/ if
# FP5_COVERART_STAGE is set, else ~/.local/share/fp5-coverart-staging/
```

On the phone, copy the staging directory, then as root:

```
run0 sh install-obexd-version.sh
run0 sh install-obexd-version.sh --restart-obex
```

`--restart-obex` restarts only the user `obex.service`, and only when no
Bluetooth device is connected and no call is active. It never restarts
bluetoothd, PipeWire or WirePlumber.

Rollback (same safety check if `--restart-obex` is passed):

```
run0 sh /var/lib/fp5-backup/<stamp>-coverart-pbap/rollback.sh --apply
```

The Tesla may need a phone-book refresh, or forget-and-pair, after the
new obexd is running.
