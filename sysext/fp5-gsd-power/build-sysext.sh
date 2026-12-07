#!/bin/sh
# Pack fp5-gsd-power_0.26.1205.1.raw (EROFS, LZ4 HC, blocksize 12).
#
# The payload is one executable: the patched gsd-power. Build that binary
# first from Debian gnome-settings-daemon 51.0-2 plus
# patches/0001-power-re-arm-idle-mode-on-resume-without-unblanking.patch
# using the meson flags in README.md. This script does not compile it.
#
# Usage: build-sysext.sh GSD_POWER [OUTPUT.raw]
# Requires: mkfs.erofs, fsck.erofs (erofs-utils). Run as root so the
# image is owned by uid 0 (--all-root as well).
set -eu

BIN=${1:?path to gsd-power}
OUT=${2:-./fp5-gsd-power_0.26.1205.1.raw}
V=0.26.1205.1
NAME=fp5-gsd-power
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
PATCH=$(ls "$HERE"/patches/0001-power-re-arm-idle-mode-on-resume-without-unblanking.patch)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p \
  "$STAGE/usr/libexec" \
  "$STAGE/usr/lib/extension-release.d" \
  "$STAGE/usr/share/doc/$NAME"

install -m 0755 "$BIN" "$STAGE/usr/libexec/gsd-power"
install -m 0644 "$PATCH" "$STAGE/usr/share/doc/$NAME/$(basename "$PATCH")"

cat > "$STAGE/usr/share/doc/$NAME/README" << EOF
fp5-gsd-power $V

Replaces /usr/libexec/gsd-power. Built from Debian gnome-settings-daemon
51.0-2, the same source as the phone binary, plus:

  $(basename "$PATCH")

After an idle suspend, handle_resume_actions() left current_idle_mode at
sleep, blank, or dim. idle_set_mode() then dropped later dim, blank, and
sleep watches. This build resets the mode to normal on resume and adds
the watches again. It does not turn the panel on when a user-active watch
is still armed, so a modem or RTC wake leaves the screen off. The power
key is input and still turns the screen on. Opening the lid still turns
the screen on.

This sysext supersedes /etc/systemd/system/fp5-gsd-power-idle-rearm.service
(pkill -KILL gsd-power one second after resume). That unit is not in this
image. Leave it disabled once this file is the gsd-power that is running:
killing the process starts a new one, and startup calls enable_monitors(),
which turns the screen on after an unattended resume.
EOF

printf 'ID=bengalos\nVERSION_ID=%s\nARCHITECTURE=arm64\nSYSEXT_SCOPE=system\n' "$V" \
  > "$STAGE/usr/lib/extension-release.d/extension-release.${NAME}_${V}"

chown -R 0:0 "$STAGE"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
mkfs.erofs -zlz4hc,12 -T0 -U 00000000-0000-0000-0000-000000000000 --all-root \
  "$OUT" "$STAGE"
fsck.erofs "$OUT"
file "$OUT"
sha256sum "$OUT"
chmod 0444 "$OUT"
echo BUILD_OK
