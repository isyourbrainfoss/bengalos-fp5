# Fairphone 5: internal UFS install

BengalOS on this phone lives on the internal UFS, inside the Android `userdata` partition, since 14 Nov 2026. This file is that install, how the phone boots, how updates are published and applied, and the revert and flash rules.

Sources are this repo (`feed/`, `scripts/`, `image/`, `uboot/`, `records/` was not needed, `packaging/` has no install path) and the desk notes under `<desk>/fp5/` (chiefly `internal-install/official-20261114/` and `notes/`). Times are Europe/Oslo. A fact this pass could not re-check is marked **unverified**. No command below is a new recipe: each write command is one that a desk note already records.

The October plan (spare microSD, RAM-booted U-Boot, Nura left on `boot_b`) is [flash-runbook.md](flash-runbook.md). It is history. Do not follow it as the current procedure.

## From the microSD to the internal UFS (14 Nov 2026)

Before this day the phone ran BengalOS from a microSD. The U-Boot used for that was a RAM boot (`fastboot boot`) of the fast-20261104 SD image, which has UFS off. The U-Boot tree in this repo is that SD-only build: [uboot/static-checks.txt](../uboot/static-checks.txt) shows no UFS driver and no `scsi_scan`, so it cannot see internal storage.

The 13 Nov plan (`<desk>/fp5/internal-install/PLAN.md`) was a dry run and would have copied the running SD usr. The procedure that ran is the official-style install under `<desk>/fp5/internal-install/official-20261114/`. It put **BengalOS 0.26.1113.1** (generic arm64 usr, verity and signature kept, roothash `82a377d3d20409981d774f09649151606fd8ac46879ab8cc6451345462017be6`) into a nested GPT on `userdata` (`sda17`, 4096-byte sectors). The SD image is 512-byte sectors and was not copied onto the UFS.

What ran, in order:

1. **15:27, T1v2, RAM only.** `fastboot boot` of `u-boot-fp5-internal-v2-t1diag.img` (sha256 prefix `b0635460`). U-Boot saw 6 UFS LUNs. `userdata` had no ESP yet, so it fell through to the microSD and booted BengalOS **0.26.1109.1**. A desk-side serial echo aborted autoboot; the desk then ran the image's own `bootcmd`. Nothing was written. Slot stayed `b` (`slot-successful:b` no, `slot-retry-count:b` 7).
2. **16:25 and 16:41, W0 failed, cleanup held.** The first run aborted because `/etc/localtime` is a symlink into `/usr`, and a udev rule flipped `sda17` read-only when the repart loop closed, so the ESP and root writes were lost. The retry aborted because the kernel already had partition nodes from that GPT. Both times the exit handler put `sda17` back read-only, dropped the loops, and removed the btrfs snapshot. The outer GPT was unchanged. After the retry, `sda17` had no partition table.
3. **16:54–16:57, W0 v3, success.** `install-internal.sh --execute W0` on the phone. Only `sda17` was written. `verify-internal.sh --device` at 16:57:36 reported 43 OK / 0 FAIL. Usr A matched the bundle. The nested GPT:

   | Part | Label | Size |
   |---|---|---|
   | p1 | `esp` | 1536 MiB |
   | p2 | `BengalOS-0.26.1113.1-vs` | 16 KiB (the checker prints 0 MiB) |
   | p3 | `BengalOS-0.26.1113.1-v` | 600 MiB |
   | p4 | `BengalOS-0.26.1113.1` | 7680 MiB |
   | p5–p7 | `_empty` (usr B sig / verity / usr) | 16 KiB / 600 MiB / 7680 MiB |
   | p8 | `BengalOS-root` (btrfs) | 12288 MiB |
   | p9 | `BengalOS-home` (ext4) | 188753 MiB |

   The ESP held `EFI/BOOT/BOOTAA64.EFI` (144384 bytes), `BengalOS_0.26.1113.1.efi`, and `fp5-fallback-bos1113-plain.efi`. `loader.conf` had no pinned file name. The root seed masked `qbootctl.service` and installed the internal UFS udev rule (userdata stays writable, every other UFS partition stays read-only). Home was copied from the SD (`fp5.home` present, 6.0 GiB used). Four sysexts were on the image: `fp5-device`, `fp5-ims-app`, `fp5-qtee`, `fp5-volte-modules`, all `0.26.1113.1`.

4. **17:02, RAM boot of the same t1diag image, now with an ESP.** U-Boot mapped `userdata` and loaded `BOOTAA64.EFI` (144384 bytes). At 17:14 the phone answered neither SSH nor fastboot. The 17:14 note lists two **unverified** guesses (a first-boot prompt, or a hang in the UKI). The 22:12 read-only checks are that same boot (uptime from about 17:05): `0.26.1113.1`, root `loop0p8` and `/usr` `loop0p4` on a loop over `sda17`, `/home` `loop0p9`, ESP `/boot` = `loop0p1`, firmware "Das U-Boot", systemd-boot, default and selected `BengalOS_0.26.1113.1.efi`, fallback entry present. `ssh.service` had been active since 21:45, after config was seeded onto the new root. So this boot did reach userspace. Nothing was flashed.

5. **22:36–22:56, files on the running root only.** The IMS guard and two other `/opt/fp5-imsd` files no longer require the SD root device (`/dev/mmcblk2p8`). Seed files that the SD had and the new root lacked (console-setup, sensors helper, hostname) were copied. No fastboot, no reboot, no sysupdate. Backup on the phone: `/var/lib/fp5-internal-fixes-backup-20261114/`.

6. **23:04, owner yes for W2**, in these words: `Ja, kjør W2 (set-active a, flash boot_a med v2, slett dtbo_a)`. At 23:09, those three writes, once:
   - `fastboot --set-active=a`
   - `fastboot flash boot_a` of `u-boot-fp5-internal-v2.img`, 720896 bytes, sha256 `51aa907d0c6a136c9c83d48722c7cc93a765ff7b4969a7efde6756fff2208535`
   - `fastboot erase dtbo_a`

   The v1 image (`1f6b41df…`) was not used. `boot_b`, `dtbo_b`, `vbmeta`, abl, xbl, the other firmware partitions, `super`, `persist`, and the modem partitions were not written. `--set-active=a` cleared `slot-successful:a` (it had been `yes`) and set `slot-retry-count:a` to 7. `fastboot reboot` at 23:09:46. Uptime started 23:10:02. The production v2 image does not open the USB serial gadget unless the U-Boot menu does, and autoboot was not interrupted. The OS was **0.26.1113.1** from `sda17` again, firmware "Das U-Boot", selected UKI `BengalOS_0.26.1113.1.efi`.

`userdata` before W0 was Android's data area. W0 replaced it. Android on slot A cannot use that partition afterwards.

## How it boots

The chain after W2:

1. ABL loads the active slot. That is slot `a`. `boot_a` holds U-Boot internal v2. This build has UFS, SCSI, and blkmap. It looks at the internal ESP first and falls back to the microSD. U-Boot's own fastboot and EFI capsule update are compiled out. The env file is on the desk (`fp5-internal.env`), not in this repo's `uboot/`.
2. U-Boot maps the Android `userdata` partition and runs `bootefi bootmgr`, which loads `EFI/BOOT/BOOTAA64.EFI` (systemd-boot) from the ESP inside that partition.
3. Linux does not parse the nested GPT. systemd attaches `userdata` with a loop (`ID_PART_GPT_AUTO_ROOT_DISK_NEEDS_LOOP`). On the 14 Nov boot the ESP was `loop0p1`, root `loop0p8`, `/usr` `loop0p4`, home `loop0p9`. A 19 Nov note still describes `/boot` as `loop0p1` on `sda17`.
4. systemd-boot loads the UKI. At install, `loader.conf` was `default BengalOS_*`, `timeout 5`, with no single file name pinned. On 15 Nov that default was changed to `default *_0.*` (see below).

The image rule [61-bengalos-fp5-ufs-readonly.rules](../image/device-fp5/mkosi.extra/usr/lib/udev/rules.d/61-bengalos-fp5-ufs-readonly.rules) still makes every UFS partition except `super` read-only, which would make an internal root read-only. The install seed puts the same file name under `/etc`, and that copy also exempts `userdata`. Verify on 14 Nov reported "internal UFS rule (userdata writable, rest RO)". **Unverified:** that `/etc` copy was not re-read for this doc, so a later edit could have changed it.

### UKI boot counting

Boot counting was off at install. The UKI name was `BengalOS_0.26.1113.1.efi`, with no `+N` suffix.

On 15 Nov 10:42 the owner approved turning it on. `/etc/sysupdate.d/20-uki.transfer` was set to the official pattern order and `TriesLeft=3` / `TriesDone=0`. The copy in this repo matches that later state: [20-uki.transfer](../feed/sc7280/bundle/sysupdate.d/20-uki.transfer) writes `%M_@v_%a+@l.efi` first, with `TriesLeft=3`, `TriesDone=0`, and `InstancesMax=2`. A new UKI is therefore installed with three tries. `InstancesMax=2` keeps the previous UKI and drops the one before that. If the new UKI does not finish booting, systemd-boot counts down and the previous UKI is the one that remains selected. An entry with zero tries left sorts last.

systemd-boot 262 on this phone mishandles the case of a counted UKI name (desk note `docs/UPSTREAM-NOTES.md`, 15 Nov). The first counted boot of 0.26.1114.1 did not match `default BengalOS_*`, so 1113.1 booted. The loader then renamed the file to a lower-case `bengalos_…` name, and sysupdate (case-sensitive `BengalOS`) treated 1114.1 as incomplete. Two workarounds were installed that morning:

- `loader.conf` `default *_0.*`. The pattern has no letters, so case folding cannot miss it, and it does not match `fp5-fallback*`.
- `fp5-uki-case-fix.service`, which renames `bengalos_*.efi` under `EFI/Linux` back to `BengalOS_*`, skips an entry whose counter is still pending, and does not touch `fp5-fallback*`.

The carried-fixes manifest records that unit as present on the phone on 26 Nov 2026. It did not have to run on the 0.26.1124.3 boot (no `bengalos_*.efi` that boot). A 5 Dec 2026 desk note still describes the image seed as `default *_0.*` and says this phone boots U-Boot, then systemd-boot. That note did not read the phone's `loader.conf`. **Unverified:** the phone's `loader.conf` text, and whether `fp5-uki-case-fix.service` is still enabled, on 5 Dec 2026.

### Fallback entry

`fp5-fallback-bos1113-plain.efi` was written at install: same 1113.1 kernel and usr hash, no FP5 cmdline extras, no boot counter. The U-Boot menu (hold Vol-Down) has "Boot microSD (fallback)", and U-Boot also falls back to the microSD when the internal ESP does not load. That automatic SD fallback was observed at 15:27, before W0, when `userdata` had no table.

By 17 Nov the fallback UKI's usrhash was still the 1113.1 hash, while the internal usr slots were newer, so it no longer selected a usr that was on the disk. It was still in the systemd-boot menu on 19 Nov. **Unverified:** whether that file is still on the ESP after the later updates.

The systemd-boot menu is also mirrored on the U-Boot USB ACM console when that gadget is up. The 5 Dec note says to use that console to pick a one-off entry, and that `bootctl set-oneshot` is not the path used here.

### ABL slot bit, separate from the UKI counter

Nothing in BengalOS is allowed to mark an ABL slot successful (see the safety rules). U-Boot v2 has `CONFIG_ANDROID_AB` unset, so it cannot do it either. The boot that followed W2 decremented `boot_a` retry from 7 to 6 and left successful clear. That matches the reference ABL's "unsuccessful slot, one normal boot" step. The runbook still marks the rest of Fairphone's ABL as unverified against the reference source.

On 15 Nov at 08:51 the successful bit (GPT attribute bit 54) was set on `boot_a` only. The first apply was refused (`Operation not permitted`) and left the pre-image. The second apply wrote four sectors on `sde` and read back `boot_a` successful, retry still 6, `boot_b` unchanged (`0x003a000000000000`). `qbootctl` was not used. This was a one-time repair so the retry counter would stop. It is not a procedure to repeat. A 19 Nov note says a sysupdate does not clear that bit. **Unverified:** no later `getvar` is in these sources, so the bit and the retry count on 5 Dec 2026 were not re-read.

## How updates work

`systemd-sysupdate` A/B-updates usr (partition slots inside `userdata`) and the UKI. Transfer files set `Verify=no` and fetch one directory, the GitHub release [`fp5-feed`](https://github.com/isyourbrainfoss/bengalos-fp5/releases/tag/fp5-feed):

`https://github.com/isyourbrainfoss/bengalos-fp5/releases/download/fp5-feed/`

One rolling tag is required because sysupdate's url-file source takes a single directory (systemd issue 41977). A version is offered only when every enabled transfer has an asset for it. `SHA256SUMS` is uploaded last, so clients see the version only once the index lists it.

### What 14 Nov installed, and what the feed is now

The 14 Nov image was an official sdm845-lineage usr plus an FP5 UKI and four sysexts. The GitHub `SHA256SUMS` was still HTTP 404 that evening (the feed note called it a placeholder). From 15 Nov, `auto/fp5-feed-auto.sh` on the desk published later versions the same way. In this repo, [feed/auto/](../feed/auto/README.md) is that old job: it exits `CHECK_FAILED` and publishes nothing once the index contains a `BengalOS_*.usr.raw.xz`.

Current images are variant `sc7280` (kernel `7.2.8-sc7280-fp5+`). The publisher is [feed/sc7280/stage-release.sh](../feed/sc7280/stage-release.sh). `--dry-run` is the default and uploads nothing. `--publish` uploads to `fp5-feed` only after every gate passes, assets first and `SHA256SUMS` last. The release directory holds the UKI, `usr`, `usr-verity`, `usr-verity-sig`, `BengalOS-waydroid-sysext`, and the fp5 sysexts `fp5-modemmanager`, `fp5-frunk-qs`, `fp5-phoc`, `fp5-phosh`, `fp5-gnome-calls`, `fp5-waydroid-fix`, `fp5-device`, `fp5-ims-app`, and `fp5-qtee`. There is no `fp5-volte-modules` asset for this kernel. The repo status names the current release **0.26.1205.1**.

Sysexts are version-locked (`VERSION_ID`). A new usr does not keep the previous version's sysexts. `InstancesMax=2` on the sysext transfers keeps two versions of each file under `/var/lib/extensions`.

### Phone-side gates

[feed/sc7280/bundle/README.md](../feed/sc7280/bundle/README.md) and `apply.sh` are the phone installer. The checked-in `install.sh` / `apply.sh` are pinned to installing **0.26.1127.2** over **0.26.1124.3**. `install.sh` is run as user `fp5`, calls `run0` once, and does not reboot. A bundle for 0.26.1205.1 is not in this tree. **Unverified:** the exact phone-side script used for 0.26.1205.1.

`apply.sh` refuses the update unless all of these hold. They were added on 28 Nov 2026 after 0.26.1127.1 installed a UKI and sysexts and no usr (the usr transfer files were symlinks to `/dev/null`, and `cp -a` wrote through them), so the new UKI waited for a usr partition that was never written and the screen stayed black.

1. Each `/etc/sysupdate.d` destination is removed before the copy, so a `/dev/null` mask is replaced and not written through.
2. [check-usr-transfers.sh](../feed/sc7280/check-usr-transfers.sh): `10-usr-verity-sig`, `11-usr-verity`, `12-usr`, and `20-uki` are regular, non-empty files. A symlink is `CHECK_FAILED`.
3. `systemd-sysupdate list <version>` shows usr, usr-verity, and usr-verity-sig before `update` runs.
4. `check-new` prints exactly that version, and the list's newest entry is that version.
5. Slot labels come from the on-disk GPT (`gpt-labels.py`, 512- or 4096-byte sectors), not from udev. Before `update`, the running `/usr` slot is `BengalOS-<prev>`. After it, `BengalOS-<version>`, `-v`, and `-vs` exist, every `BengalOS-<prev>*` label is unchanged, the previous UKI's bytes are unchanged, and the new UKI name contains a boot counter (`+`).

`apply.sh` then re-masks `30-fp5-volte-modules.transfer`, `dev.transfer`, and `waydroid.transfer` with `/dev/null`. In this repo the first two of those are already symlinks to `/dev/null`. The waydroid sysext is sha256-checked in the bundle and copied into `/var/lib/extensions` after a successful update. sysupdate does not fetch it. The rollback script written beside the backup restores `/etc/sysupdate.d` only. It does not delete a slot or a UKI, and it does not reboot.

On 19 Nov a `systemd-sysupdate update 0.26.1118.1` stopped after writing the verity and verity-sig partitions and before usr and the UKI. A second `update` then hit a systemd 262 assertion (upstream issue 42186) and wrote nothing more. The note's recommended recovery was `systemd-sysupdate vacuum` (pending partitions back to `_empty`) and then a detached `update`. Later that evening the phone was on 0.26.1118.1 (`notes/PHOSH-DEATH-20261119-2204.md`). **Unverified:** which commands actually finished that update. Those two commands are the proposal in the note, not a confirmed log.

### Publish gates

[feed/sc7280/README.md](../feed/sc7280/README.md): `stage-release.sh` stops, prints `CHECK_FAILED`, and does not upload, unless all of these pass. The same gates run on `--dry-run`.

- [scripts/check-carried-fixes](../scripts/check-carried-fixes) with `--profile daily`, `--kernel-uname 7.2.8-sc7280-fp5+`, and `--uki`. When `--usr-tree` is passed, `fp5-pstore-ramoops-image` is checked too, and `cameractrl` must be in the tree unless that exact version is listed in [feed/sc7280/accepted-usr-absence.txt](../feed/sc7280/accepted-usr-absence.txt). 0.26.1127.2 and 0.26.1205.1 are listed.
- `check-usr-transfers.sh` on `feed/sc7280/bundle/sysupdate.d`.
- [check-uki-initrd.py](../feed/sc7280/check-uki-initrd.py): the UKI `.initrd` is adjacent zstd frames, with no NUL between frames, and the unpacked cpio contains `modules.dep`, `dm-verity.ko`, and `panel-raydium-rm692e5.ko`. The 0.26.1127.1 UKI failed this because ukify padded with `0x00`. That pad was not the black screen. The kernel skips the NUL. The gate keeps the initrd auditable.
- `feed/auto/tests/carry-reviewed.sh`.
- Every asset is under 2 GiB.
- `feed/sc7280/secret-audit.py`. It prints rule names and counts only.

`fp5-volte-modules` is skipped for `7.2.8-sc7280-fp5+`. `oops=panic` fails the pstore image check.

## Revert

Each write needs an explicit owner yes. Read-only checks do not.

| Situation | What the notes say |
|---|---|
| New UKI does not finish booting | Boot counting (`TriesLeft=3`) falls back to the previous UKI. `InstancesMax=2` is what keeps that previous UKI. The menu timeout is 5 seconds. |
| Pick another entry once | U-Boot menu: hold Vol-Down. systemd-boot menu: U-Boot USB ACM console. `bootctl set-oneshot` is not the path these notes use. |
| Internal OS broken, U-Boot still fine | U-Boot menu "Boot microSD (fallback)", or the automatic fallback when the internal ESP fails to load. From the SD, the 14 Nov rollback note's read-only check is `verify-internal.sh --device /dev/sda17`. That script is on the desk, not in this repo. |
| Back to the pre-W2 `boot_a` / `dtbo_a` | Dumps taken before W2, still hash-ok that night: `boot_a-preW2.img` sha256 `634a82588cbb715173b50e20d9c6b96d35293c484e9b8f419fffa52009335682`, `dtbo_a-preW2.img` sha256 `10f196954a676eb63b5a069490267dfbe2dfcde22c48ea891ba753a01dcb100a`, under `<desk>/fp5/internal-install/official-20261114/dumps-preW2/`. The recorded commands are `fastboot flash boot_a` and `fastboot flash dtbo_a` of those files, after `sha256sum -c`. `vbmeta_a` was not written by W2. Restoring these boots the old Android `boot_a`. Android still cannot use `userdata` until that partition is erased, which destroys the internal BengalOS. |
| `boot_b` | W0 and W2 did not write it. The 10 Nov / pre-install image named for it is sha256 `7cf8dd1e2ba5042ebc4fff3bc4f4f46506416aeb10c600bdc85f542f26821015`. **Unverified:** those bytes were not re-read after 14 Nov. Flashing it is `fastboot flash boot_b` of that file, and only with an owner yes. |
| Android again | Needs the `boot_a` / `dtbo_a` restore above, slot `a`, and a wipe of `userdata` and `metadata`. The 14 Nov rollback note names `fastboot erase userdata`, `fastboot erase metadata`, or `fastboot -w`, or recovery's factory reset. Any of those destroys the internal BengalOS. Back up home first. The U-Boot menu item for that backup is "USB mass storage: userdata only". |
| A sysupdate that should not have been attempted | The `apply.sh` backup restores `/etc/sysupdate.d` only. It leaves the new slot and the new UKI in place. |
| Nura-era `boot_b` from October | [flash-runbook.md](flash-runbook.md) §5. That image is not the current `boot_a`. |

Re-running W0 builds a new `userdata` from scratch and needs approval again. Home is copied again from the microSD only if that card still has it.

## Hard safety rules

These are the standing rules. The 14 Nov W2 lines above are the one approved exception, already done. They are not a template.

- **Never run `qbootctl`, in any form, including `-m`.** It can brick the FP5. Recovery is EDL at a Fairphone repair centre ([Nura wiki](https://wiki.nura.eco/wiki/Fairphone_5_(fairphone-fp5)), [qbootctl#4](https://github.com/linux-msm/qbootctl/issues/4)). The image postinst [50-fp5-remove-qbootctl.sh.chroot](../image/device-fp5/mkosi.postinst.d/50-fp5-remove-qbootctl.sh.chroot) purges the package and masks the unit. On 14 Nov the official 1113.1 usr still shipped `qbootctl` 0.2.2-2, and the seed masked the unit. The binary was present that night. It was not run. **Unverified:** whether 0.26.1205.1 still contains the binary.
- **Type an explicit `_b` partition name** for any new fastboot flash. Never `fastboot flash boot`, never `--slot`, never `flashall`, `update`, or `-w` as a casual flag. The October runbook records that `unlock_critical` is on, so a wrong name is not refused. `unlocked: yes` was the getvar on 14 Nov. **Unverified:** that flag was not re-read later.
- **An explicit owner yes before flashing `boot` or `dtbo`, or erasing `userdata`.** One yes covers the writes named in that yes. W2's yes covered three writes and no others.
- Slot switches, when done at all, are `fastboot --set-active=a` or `=b`, with that same yes. `--set-active` clears the successful bit and re-arms the retry counter. That happened to slot `a` at W2. Do not use `--set-active` as a way to mark a slot successful.
- Do not relock (`flashing lock` / `lock_critical`). Do not run Fairphone's `flash_fp5_factory.sh`.
- Do not write `persist`, `fpconfig`, `fpconfig_persist`, `modemst1`, `modemst2`, `fsg`, `fsc`, `super`, `metadata`, `misc`, `frp`, `devinfo`, `vbmeta`, abl, xbl, or the other firmware partitions. `metadata` is erased only as part of an approved Android restore, together with `userdata`.
- Do not hand-edit ABL GPT attribute bits, and do not run `sgdisk` against `sde`, as a way to mark a slot. The 15 Nov bit write was a single approved repair. The October runbook's refusal of that class of edit still stands for anything further.
- `zz-qcom-bootimg` (the hook that writes a boot image to the active `boot` partition) is removed by the same postinst. Leave it out.

## Unverified

Collected so a later check can close them. Everything else in this file is taken from the notes and repo files named above.

- The phone's `loader.conf` on 5 Dec 2026, and whether `fp5-uki-case-fix.service` is still enabled. Last sourced edit is 15 Nov (`default *_0.*`). The unit was present on 26 Nov.
- Whether `fp5-fallback-bos1113-plain.efi` is still on the ESP. Last seen in the menu on 19 Nov, already pointing at a usr generation that was no longer installed.
- `slot-successful:a`, `slot-retry-count:a`, and the `boot_b` bytes after 15 Nov 08:51. No later getvar or dump is in these sources. A 19 Nov note says sysupdate does not clear the successful bit.
- The `/etc` copy of the UFS read-only rule after 14 Nov.
- Which commands finished the half-written 0.26.1118.1 update. The vacuum-then-detached-update sequence is the proposal, and the phone was on 0.26.1118.1 later that evening.
- The phone-side apply script for 0.26.1205.1. This repo's `apply.sh` is pinned to 0.26.1127.2 over 0.26.1124.3.
- Whether the running image still has a `qbootctl` binary. The 1113.1 usr did. This repo's postinst removes it.
- `dm-verity` was not enforcing on the 14 Nov 22:12 boot (a later empty `usrhash=` and `usr=unprotected` on the cmdline, `/usr` a raw erofs). Not re-checked here.
- Fairphone's ABL beyond the one observed decrement of `boot_a` retry (7 to 6) on the W2 boot. The October runbook already marks the reference-ABL comparison unverified.
