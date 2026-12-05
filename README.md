# bengalos-fp5

An **experimental, unofficial** port of [BengalOS](https://salsa.debian.org/BengalOS-team) (Debian/Phosh) to the **Fairphone 5** (QCM6490 / sc7280).
This is not affiliated with or endorsed by Fairphone or the BengalOS team.

The repo holds the notes, patches, configs and scripts for that port. Large build artifacts and proprietary firmware blobs are not in the repo.

The owner runs this setup with AI assistance (Grok).

## Status

This phone is a daily driver. BengalOS was installed to the internal UFS on 14 November 2026. Since 17 November 2026 it has been the owner's only phone, on his main number. As of 5 December 2026 that is three weeks since the internal install.

Current release: **0.26.1205.1**. Kernel 7.2.8, uname `7.2.8-sc7280-fp5+`, build `#fp5.3`.

Updates are A/B via `systemd-sysupdate`, from the GitHub release [`fp5-feed`](https://github.com/isyourbrainfoss/bengalos-fp5/releases/tag/fp5-feed). New UKIs are installed with systemd-boot boot counting (`TriesLeft=3`, `InstancesMax=2` in [`feed/sc7280/bundle/sysupdate.d/20-uki.transfer`](feed/sc7280/bundle/sysupdate.d/20-uki.transfer)). If the new UKI does not finish booting, boot counting falls back to the previous UKI. The bundle's transfer files set `Verify=no` and fetch that release over HTTPS.

Current images are published with [`feed/sc7280/stage-release.sh`](feed/sc7280/stage-release.sh). `--dry-run` is the default and uploads nothing. `--publish` uploads to `fp5-feed` only after every gate passes (assets first, `SHA256SUMS` last). See [`feed/sc7280/README.md`](feed/sc7280/README.md). The phone-side install gates are in [`feed/sc7280/bundle/README.md`](feed/sc7280/bundle/README.md).

[`feed/auto/fp5-feed-auto.sh`](feed/auto/fp5-feed-auto.sh) is the older sdm845 job. It exits `CHECK_FAILED` and publishes nothing once the `fp5-feed` index lists a `BengalOS_*.usr.raw.xz`. See [`feed/auto/README.md`](feed/auto/README.md).

Before publish or install, every image and sysext set is checked against the full carried-fixes list and the boot/UKI integrity checks. The list check is [`scripts/check-carried-fixes`](scripts/check-carried-fixes) with profile `daily` and the UKI. The integrity checks require the usr, verity and UKI transfer files to be regular files, the UKI initrd to be adjacent zstd frames, the new UKI name to carry a boot counter, and the previous UKI to be unchanged. A failed gate prints `CHECK_FAILED` and does not upload or apply.

[`docs/install.md`](docs/install.md) is how this phone was installed on internal UFS, and how it boots and updates. [`docs/flash-runbook.md`](docs/flash-runbook.md), [`docs/prep-plan.md`](docs/prep-plan.md), [`docs/public-prep.md`](docs/public-prep.md) and [`docs/nura-to-bengalos-migration.md`](docs/nura-to-bengalos-migration.md) are the October 2026 bring-up notes. The status above is the state on 5 December 2026.

## Carried local changes

The checklist is [`feed/carried-fixes/manifest.yaml`](feed/carried-fixes/manifest.yaml). The prose list is [`docs/CARRIED-FIXES.md`](docs/CARRIED-FIXES.md). Counts are from that manifest at commit `88c42c3` (82 items).

| Scope | Items |
|---|---:|
| image | 6 |
| sysext | 10 |
| on-device | 65 |
| version-conditional | 1 |

`upstreamable` in the manifest is `yes`, `later`, or `no`:

| upstreamable | Items |
|---|---:|
| yes | 6 |
| later | 36 |
| no | 40 |

## What works

Daily use, as carried in the manifest:

- VoLTE calls through `imsd` (`fp5-imsd`). The carried ModemManager keeps the IMS bearer across a suspend disconnect (`mm-keep-ims-bearer`).
- Fingerprint unlock through the fp5-qtee broker and QTEE (`fp5-qtee`).
- Bluetooth HFP car calls, including call history and cover art (`hfp-modem-bridge`, `fp5-coverart`).
- Waydroid (`fp5-waydroid-fix`, and the waydroid sysext the install places beside sysupdate).
- Suspend to s2idle, with ramoops/pstore crash capture on the UKI (`fp5-pstore-ramoops-image`).

## Known open issues

- The phone sometimes shuts down during s2idle. That is under investigation. ramoops is carried so a later failure can be captured. `ucsi-suspend-defer` targets charger-during-s2idle resets; it is listed only, and it is not installed.
- On kernel `#fp5.2`, about 1% of s2idle entries storm the qcom-geni Bluetooth UART IRQ, and Bluetooth stays down until reboot. That was still being seen on 5 December 2026. The image check `fp5-geni-suspend-irq-image` rejects a UKI without the mask, so a `#fp5.2` kernel is not published again. No storm has been seen on `#fp5.3` (0.26.1205.1) so far, but it has only run since 5 December 2026.
- On 5 December 2026, one GPU hang on `#fp5.3` (hangcheck, faulting task phoc) made phoc exit about a minute after recovering, which logged the session out. Under investigation.
- If `hci0` is still down after resume, `bt-resume-recovery` tries a power-on and one rfkill cycle, then asks for a reboot.
- `bin/cameractrl` is absent from the 0.26.1205.1 usr. That absence is accepted only for 0.26.1127.2 and 0.26.1205.1 ([`feed/sc7280/accepted-usr-absence.txt`](feed/sc7280/accepted-usr-absence.txt)).
- The NFC devicetree node is still a draft: [`kernel/patches/0004-DRAFT-arm64-dts-qcom-fp5-add-ST21NFCD-NFC-node-untes.patch`](kernel/patches/0004-DRAFT-arm64-dts-qcom-fp5-add-ST21NFCD-NFC-node-untes.patch).

## Upstream

The base is official BengalOS, Debian, and Phosh. The aim is to contribute back the smallest upstreamable pieces.

Upstream's sc7280 profile is [`device-sc7280`](https://salsa.debian.org/agx/bengalos-recipes/-/tree/otter/mkosi.conf.d/mkosi.profiles/device-sc7280) on the `otter` branch of agx/bengalos-recipes (`e179ae35`, 4 December 2026). BengalOS-team [`bengalos-recipes` `main`](https://salsa.debian.org/BengalOS-team/bengalos-recipes) has no `device-sc7280` profile as of 5 December 2026. The otter profile installs `bengalos-kernel-sc7280` and lists the Fairphone 5 and SHIFT Otter devicetrees. Official [`bengalos-firmware`](https://salsa.debian.org/BengalOS-team/pkgs/bengalos-firmware/-/tree/main/sc7280/firmware/qcom/qcm6490/fairphone5) added the FP5 GPU firmware `a660_zap.mbn` the same day (`4d6cdb45`).

`upstreamable: yes` at `2532e71`:

- `fp5-phoc-resume`
- `fp5-phosh-invalid-scale`
- `iio-broadcast-has`
- `waydroid-notify-follow-owner`
- `callaudiod-selectmode-binary`
- `ucsi-suspend-defer`

## ⚠️ Never run `qbootctl` on the Fairphone 5

**Do not run `qbootctl` on the FP5. It can brick the phone.** The image patches in [`image/patches/`](image/patches/) remove qbootctl entirely for this reason.
See the [Fairphone 5 page on the Nura wiki](https://wiki.nura.eco/wiki/Fairphone_5_(fairphone-fp5)) and [linux-msm/qbootctl#4](https://github.com/linux-msm/qbootctl/issues/4).
Slot changes, when done at all, use fastboot with an explicit partition name, and only after an explicit owner yes. See [`docs/install.md`](docs/install.md). The 27 Oct plan is [`docs/flash-runbook.md`](docs/flash-runbook.md).

## Layout

| Path | Contents |
|---|---|
| [`audio/`](audio/) | PipeWire bluez5 patches for car HFP (1.6.11 and 1.6.12), the overlay build record, and `fp5-hfp-spa-guard`. |
| [`docs/`](docs/) | [`docs/install.md`](docs/install.md) (internal UFS install), the October flash runbook and bring-up notes, fingerprint prep, and [`docs/CARRIED-FIXES.md`](docs/CARRIED-FIXES.md). |
| [`feed/`](feed/) | `fp5-feed` publishing: `sc7280/` stages current images, `auto/` is the old sdm845 job, `carried-fixes/` is the manifest and checker, `sysext/carry/` holds the pinned ModemManager and frunk payload. |
| [`fingerprint/`](fingerprint/) | BengalOS port of [fp5-qtee](https://github.com/isyourbrainfoss/fp5-qtee): patches, systemd units, polkit, sysext build, Debian skeleton. |
| [`firmware/`](firmware/) | droid-juicer config for the FP5. Config only, no firmware blobs. |
| [`image/`](image/) | mkosi `device-fp5` profile, recipe patches (including the qbootctl purge), and a draft diff against `device-sc7280`. |
| [`ims/`](ims/) | Userspace alarm that wakes the phone from s2idle before the IMS registration grant expires. |
| [`kernel/`](kernel/) | Config fragments and patches on Debian linux-sc7280 7.2.8: QTEE, USB charger-detect, draft NFC, FocalTech fingerprint, ramoops, and the qcom-geni suspend IRQ mask. `kernel/patches/upstream-rebase/` is that IRQ fix on mainline and is not applied to this tree. `kernel/patches/optional-pmic-glink-rfc/` is not applied either. |
| [`packaging/`](packaging/) | User-level `fp5-health` timer. Install is [`packaging/fp5-health/install.sh`](packaging/fp5-health/install.sh), run by the user. |
| [`records/`](records/) | SHA256SUMS of local build artifacts that are not published. |
| [`scripts/`](scripts/) | `check-carried-fixes`, `check-carried-fixes-sysexts`, and `simg2img.py`. |
| [`sensors/`](sensors/) | iio-sensor-proxy retry drop-in after a failed start. |
| [`sysext/`](sysext/) | Note for the 0.26.1124.3 sysext set. Its build scripts live on `feat/upstream-sc7280-sysexts-1124.3`. |
| [`uboot/`](uboot/) | U-Boot Tauchgang SD-boot env, config fragment, and static checks. |

Paths in the docs such as `build/...` refer to a local build workspace. `<desk>` marks a path on a private machine that is not published.

## Licenses

No license has been chosen for the repository as a whole yet (**undecided**). Individual parts:

- Kernel patches in `kernel/patches/` are **GPL-2.0** (same as the Linux kernel). The FocalTech fingerprint driver and its DT node are by **Marcus Ramberg**, from [marcusramberg/nixos-fairphone-fp5](https://github.com/marcusramberg/nixos-fairphone-fp5). The pmic-glink RFC patches are by their upstream authors.
- `fingerprint/` is derived from [fp5-qtee](https://github.com/isyourbrainfoss/fp5-qtee) (GPL-2.0-only per its LICENSE).
- Patches to BengalOS recipes and U-Boot keep the license of the project they apply to.
