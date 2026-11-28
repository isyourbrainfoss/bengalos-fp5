# Phone update bundle (FP5)

What `install.sh` (user fp5) → `run0 apply.sh` puts on the phone for one
release. The working copy is built on the desk as `~/fp5-xfer-<version>/`:
these scripts, `sysupdate.d/`, `../check-usr-transfers.sh`, and `coverart/`
(obexd binaries; not in git).

Gates in `apply.sh` (added 28 Nov 2026 after the 0.26.1127.1 black screen):

1. Remove each `/etc/sysupdate.d` destination before copying, so a `/dev/null`
   mask is replaced and not written through.
2. `check-usr-transfers.sh /etc/sysupdate.d`: 10/11/12/20 must be regular,
   non-empty files for usr-verity-sig, usr-verity, usr and the UKI.
3. `systemd-sysupdate list <version>` must show the usr, usr-verity and
   usr-verity-sig resources before `update` runs.
4. `check-new` must print exactly `<version>`; the JSON-short `list` (systemd
   262: `{"current":…,"all":[…]}`) must have it as newest.
5. Slot labels are read from the on-disk GPT (`gpt-labels.py`, 512/4096-byte
   sectors), not udev: before `update` the running `/usr` slot must be
   `BengalOS-<prev>`; after it `BengalOS-<version>`, `-v`, `-vs` must exist and
   every `BengalOS-<prev>*` entry and the previous UKI bytes are unchanged.

`stage-release.sh` runs the same transfer gate on `bundle/sysupdate.d`.

Waydroid: `waydroid.transfer` stays masked on the phone (`apply.sh` re-masks
it with volte and dev). The version-locked `BengalOS-waydroid-sysext_<version>.raw`
ships in the bundle (`waydroid/`, not in git), is sha256-checked before any
write, and is placed in `/var/lib/extensions` after a successful update.
