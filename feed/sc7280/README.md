# sc7280 feed staging

This is the publish path for Fairphone 5 images built as variant `sc7280`
(desk kernel `7.2.8-sc7280-fp5+`). It replaces `feed/auto/fp5-feed-auto.sh`
for those versions.

`feed/auto/fp5-feed-auto.sh` is the old sdm845 lineage (official usr plus the
volte UKI). The Saturday job still runs the copy under
`official-20261114/auto/`. Both that copy and `feed/auto/fp5-feed-auto.sh` on
this branch exit `CHECK_FAILED` as soon as the fp5-feed index contains a
`BengalOS_*.usr.raw.xz`, and they publish nothing. New versions are staged here.

## Stage

```sh
feed/sc7280/stage-release.sh --version 0.26.1127.1 \
  --image-dir DIR --sysext-dir DIR --uki FILE [--usr-tree DIR]
```

`--dry-run` is the default (no flag, or pass `--dry-run`). It builds the
release directory and runs every gate. It does not upload. `--publish` uploads
to the `fp5-feed` GitHub release (assets first, `SHA256SUMS` last) only after
the gates pass. The desk build does not publish.

The release directory contains every asset as `.xz`, each under 2 GiB, and a
`SHA256SUMS` that keeps every name already in the current fp5-feed index and
adds:

- `BengalOS_<version>.efi.xz`
- `BengalOS_<version>.usr.raw.xz`
- `BengalOS_<version>.usr-verity.raw.xz`
- `BengalOS_<version>.usr-verity-sig.raw.xz`
- `BengalOS-waydroid-sysext_<version>.raw.xz`
- `fp5-modemmanager`, `fp5-frunk-qs`, `fp5-phoc`, `fp5-phosh`, `fp5-gnome-calls`,
  `fp5-waydroid-fix`, `fp5-device`, `fp5-ims-app`, `fp5-qtee` (`_<version>.raw.xz`)

There is no `fp5-volte-modules` asset. That sysext belongs to the volte kernel.

## Gates

The script stops, and does not upload, unless all of these pass. A failing
gate prints `CHECK_FAILED` and exits 1. `set -euo pipefail` is on, so a
checker failure in `cmd | tee` is not hidden by `tee`. This runs on the
default `--dry-run` and on `--publish`, before any `gh release upload`.

```sh
scripts/check-carried-fixes --sysext-dir DIR --version VERSION \
  --kernel-uname 7.2.8-sc7280-fp5+ --profile daily --uki FILE
```

When `--usr-tree` is passed, the same flags run again with
`--tree DIR --only fp5-pstore-ramoops-image`, and the script also requires
`usr/bin/cameractrl` (or `bin/cameractrl`) in that tree. A missing binary
fails the gate unless that exact version is listed in
`feed/sc7280/accepted-usr-absence.txt` with a reason. 0.26.1127.2 and
0.26.1205.1 are listed because `device-sc7280-fp5` does not install
cameractrl. Any other version still fails.

- `fp5-volte-modules` is skipped for `7.2.8-sc7280-fp5+`.
- `fp5-pstore-ramoops-image` checks the default cmdline, the ramoops DTB
  node, and the kernel config. `oops=panic` fails the gate.
- Items with `needs_uki` are skipped out loud when `--uki` is omitted.
  `stage-release.sh` always passes `--uki`.
- `feed/sc7280/check-usr-transfers.sh` on the phone bundle `sysupdate.d`
  (default `feed/sc7280/bundle/sysupdate.d`): files 10, 11, 12 and 20 are
  regular files, not `/dev/null` masks.
- `feed/sc7280/check-uki-initrd.py` on the UKI (strict zstd, no NUL between frames).
- `feed/auto/tests/carry-reviewed.sh` (the keep-IMS daemon and its patch are
  the only reviewed payload delta).
- Every asset is smaller than 2 GiB.
- A secret audit of the staged files. It uses
  `internal-install/feed-auto-live/feed/auto/lab-patterns.local` and prints
  rule names and counts only.

A red gate is a stop. Do not weaken the check to make the release pass.
