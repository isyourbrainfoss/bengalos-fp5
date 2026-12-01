# libspa-bluez5 patches for PipeWire 1.6.11-2

Same fp5 changes as the 1.6.9 patches in the parent directory, regenerated
so they apply cleanly to Debian pipewire 1.6.11-2 (no fuzz).

0001 (required): configurable `bluez5.hfphsp-backend-native-modem-service`.
1.6.11 added a NULL check after `strdup` of `allowed_modem_device` in
`mm_register`; the service-name validation is inserted after that block.
The original 1.6.9 0001 fails hunk 12 on this file for that reason.

0002 (optional but used on the lab phone): number-free warn-level logs of
what the car sent, hangup diagnostics, and hangup fallback.

Stock Debian `libspa-0.2-bluetooth` 1.6.11-2 arm64 plugin sha256:

    fb77317b6a8e4d54185ee597c3e7c823fb48d8bddba3d3c1d413f017c3a62690

Patched, stripped plugin built 30 Nov 2026 on debian:forky (cross arm64):

    11cc77b8d756e47c28f856229ff5c60c6defe3f5e553caf9d1838bac162ed73d

The spa-guard overlay is only enabled when the system plugin hash matches
`stock.sha256`. After a PipeWire/spa bump, rebuild with
`audio/hfp-call-control/build/build-1611.sh` (adjust the version pins) and
update `stock.sha256` plus the carried-fixes version-tie item.

## 0003 (01.12.2026, call-risk item 9): AT+CHLD=0 releases held/waiting only

0002 treated `AT+CHLD=0` like `AT+CHLD=1` (hang up), and `mm_hangup_call()`
prefers the ACTIVE call. `AT+CHLD=0` means "release held calls / UDUB a
waiting call": a car using it to reject a waiting call would have ended the
call the driver was on. 0003 adds `mm_release_held_waiting()`: hang up the
first held or waiting call, otherwise answer ERROR (CME 3). `AT+CHLD=1`
(Tesla red button) is unchanged.

Applies on top of 0001 + 0002 here (checked on a pristine 1.6.11-2 tree with
the Debian series applied: the result is byte-identical to the built tree).
Built 01.12.2026 with `build-0003-incremental.sh` (ninja on the 30.11 build
tree, same debian:forky cross toolchain):

    libspa-bluez5.so (0001+0002+0003, stripped)
    5a889baf795b1493cfacf54cacb151222306d5069a156ee85eed638223c9dd71

Exports, imports and NEEDED are identical to the 0001+0002 build.
On the phone the overlay file is replaced atomically (rename); WirePlumber
keeps the old mapping until its next start (reboot), so 0003 is live only
after a reboot.

imsd and call waiting: imsd answers a second INVITE with 486 Busy Here, so
there is never a waiting call to release on this phone today, and the
rejected caller does not appear as a missed call. imsd's source is not
in this tree (prebuilt `/opt/fp5-imsd`), so a missed-call notice for 486s
cannot be added locally; it is documented in AVVIK as a known limit.
