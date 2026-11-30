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
