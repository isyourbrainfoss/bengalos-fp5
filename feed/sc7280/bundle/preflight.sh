#!/bin/sh
# Check the FP5 feed index lists every 0.26.1127.2 file. No root. No large download.
# Desk bundle only. Do not run this on the build machine.
set -eu
VER=0.26.1127.2
FEED=https://github.com/isyourbrainfoss/bengalos-fp5/releases/download/fp5-feed
if [ "$(id -u)" = 0 ]; then
    echo "preflight.sh runs without root" >&2
    exit 1
fi
command -v curl >/dev/null || { echo "curl missing" >&2; exit 1; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
curl -fsSL --retry 3 -o "$TMP/SHA256SUMS" "$FEED/SHA256SUMS"
# Hash the index only. Do not download usr, verity, UKI, or sysexts.
sha256sum "$TMP/SHA256SUMS" >/dev/null
need="
BengalOS_${VER}.efi.xz
BengalOS_${VER}.usr.raw.xz
BengalOS_${VER}.usr-verity.raw.xz
BengalOS_${VER}.usr-verity-sig.raw.xz
BengalOS-waydroid-sysext_${VER}.raw.xz
fp5-modemmanager_${VER}.raw.xz
fp5-frunk-qs_${VER}.raw.xz
fp5-phoc_${VER}.raw.xz
fp5-phosh_${VER}.raw.xz
fp5-gnome-calls_${VER}.raw.xz
fp5-waydroid-fix_${VER}.raw.xz
fp5-device_${VER}.raw.xz
fp5-ims-app_${VER}.raw.xz
fp5-qtee_${VER}.raw.xz
"
missing=0
for name in $need; do
    if grep -q "  ${name}\$" "$TMP/SHA256SUMS"; then
        echo "listed $name"
    else
        echo "MISSING $name" >&2
        missing=1
    fi
done
if [ "$missing" != 0 ]; then
    echo "PREFLIGHT_FAIL $VER" >&2
    exit 1
fi
echo "PREFLIGHT_OK $VER"
