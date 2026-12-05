# Sending FP5 work to BengalOS upstream

The base is official BengalOS, Debian, and Phosh. Send the smallest piece that has one upstream home, and only a piece the sender can explain.

Times below are Europe/Oslo. The two merges were read back from the Salsa API on 5 December 2026.

## What landed on 5 December 2026

[bengalos-recipes !118](https://salsa.debian.org/BengalOS-team/bengalos-recipes/-/merge_requests/118) ("Add support for SHIFT8 / otter") merged to [main](https://salsa.debian.org/BengalOS-team/bengalos-recipes) at 22:25. The merge commit is [c37f8efd](https://salsa.debian.org/BengalOS-team/bengalos-recipes/-/commit/c37f8efd2a5ad2ce6e3d349ef16faffed8cb9144). The MR head is [8682ba66](https://salsa.debian.org/BengalOS-team/bengalos-recipes/-/commit/8682ba66aacd213589165ba28ae84ba9fda04dc3). [device-sc7280](https://salsa.debian.org/BengalOS-team/bengalos-recipes/-/tree/main/mkosi.conf.d/mkosi.profiles/device-sc7280) is on that main. It installs `bengalos-kernel-sc7280` and lists `qcm6490-fairphone-fp5.dtb` and `qcm6490-shift-otter.dtb`.

[bengalos-firmware !9](https://salsa.debian.org/BengalOS-team/pkgs/bengalos-firmware/-/merge_requests/9) merged to [main](https://salsa.debian.org/BengalOS-team/pkgs/bengalos-firmware) at 21:51. The merge commit is [845e3f39](https://salsa.debian.org/BengalOS-team/pkgs/bengalos-firmware/-/commit/845e3f3961d084ab7eef870dc90f9ea752c70e58). [a660_zap.mbn](https://salsa.debian.org/BengalOS-team/pkgs/bengalos-firmware/-/blob/main/sc7280/firmware/qcom/qcm6490/fairphone5/a660_zap.mbn) is on that main. [4d6cdb45](https://salsa.debian.org/BengalOS-team/pkgs/bengalos-firmware/-/commit/4d6cdb452c790d3cdcebf82a4a4df3cdce2d1af8) is the MR head that adds the file (4 December 2026).

Further FP5 image work sits on top of this profile. The recipes README points at the [contributors manual](https://dev.phosh.mobi/docs/) and the Matrix room [#BengalOS:phosh.mobi](https://matrix.to/#/#BengalOS:phosh.mobi).

## What #BengalOS asked for

On 5 December 2026, in #BengalOS, Guido Günther (agx) suggested that Kristian submit small individual pieces he understands, on top of the merged sc7280/otter profile. David (ixit) added that AI help is fine as long as each small piece is understood. Bulk machine output stays out.

This repository is written with AI assistance (see the README). A patch goes upstream when the person sending it can explain that one change.

## Candidates

`scripts/check-carried-fixes --list` reads [feed/carried-fixes/manifest.yaml](../feed/carried-fixes/manifest.yaml). At `88c42c3` that list has six items with `upstreamable: yes` (the same six the README names at `2532e71`). The order is the order to try: a small change that is already on the phone, then the same kind of change that still needs a check, then work that is not installed.

1. `fp5-phosh-invalid-scale` — Phosh should ignore a non-positive output scale, so wlroots does not disconnect the client after resume (on the phone, `fp5-phosh`).
2. `iio-broadcast-has` — iio-sensor-proxy should broadcast `HasAmbientLight` and `HasAccelerometer`; the carry is the drop-in `70-fp5-broadcast-has.conf` (on the phone).
3. `fp5-phoc-resume` — phoc should keep the DRM output across a logind seat pause and modeset it again on resume (on the phone, `fp5-phoc`).
4. `callaudiod-selectmode-binary` — `SelectMode` should always complete in callaudiod; the idle watchdog stays a local carry, and the on-phone path was not reconfirmed on 26 November 2026.
5. `waydroid-notify-follow-owner` — Waydroid should follow the notification name owner so Android notifications survive a Phosh restart (built, not installed).
6. `ucsi-suspend-defer` — hold PMIC GLINK notifications back across s2idle, which is the upstream RFC in `kernel/patches/optional-pmic-glink-rfc/` (not built into a UKI, not installed).

`later` and `no` stay off this list. The manifest's `upstreamable_reason` says why.

## In progress

`feat/upstream-main-sc7280` rebases this repo's image pipeline onto upstream recipes `main` now that !118 is merged, so the local copy of that profile can drop. That work is on its own branch.
