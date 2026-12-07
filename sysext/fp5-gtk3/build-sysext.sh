#!/bin/sh
# Pack fp5-gtk3_0.26.1205.1.raw (EROFS, LZ4 HC, blocksize 12).
#
# The payload is one file: the patched libgdk-3.so.0.2420.32. Build that
# library first from Debian gtk+3.0 3.24.52-3 plus
# patches/0001-wayland-Finish-in-flight-presses-before-removing-seat-.patch
# using the meson flags in README.md. This script does not compile GTK.
#
# Usage: build-sysext.sh LIBGDK [OUTPUT.raw]
# Requires: mkfs.erofs, fsck.erofs (erofs-utils). Run as root so the
# image is owned by uid 0 (--all-root as well).
set -eu

LIB=${1:?path to libgdk-3.so.0.2420.32}
OUT=${2:-./fp5-gtk3_0.26.1205.1.raw}
V=0.26.1205.1
NAME=fp5-gtk3
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
PATCH=$(ls "$HERE"/patches/0001-wayland-*.patch)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p \
  "$STAGE/usr/lib/aarch64-linux-gnu" \
  "$STAGE/usr/lib/extension-release.d" \
  "$STAGE/usr/share/doc/$NAME"

install -m 0644 "$LIB" "$STAGE/usr/lib/aarch64-linux-gnu/libgdk-3.so.0.2420.32"
install -m 0644 "$PATCH" "$STAGE/usr/share/doc/$NAME/$(basename "$PATCH")"

cat > "$STAGE/usr/share/doc/$NAME/README" << EOF
fp5-gtk3 $V

Replaces /usr/lib/aarch64-linux-gnu/libgdk-3.so.0.2420.32 (SONAME
libgdk-3.so.0). Built from Debian gtk+3.0 3.24.52-3, the same source as
libgtk-3-0t64 3.24.52-3 on the phone, plus:

  $(basename "$PATCH")

GDK3 Wayland seat_handle_capabilities() freed the pointer and touch
devices when the compositor dropped those wl_seat capabilities, without
ending presses that were still down. GtkGesture keeps that GdkDevice
with no reference. The next gtk_grab_add() (HdySwipeTracker on resume)
called gtk_widget_device_is_shadowed() on the freed device and phosh
segfaulted. On the FP5 every resume flaps the seat capabilities.

The patch emits GDK_BUTTON_RELEASE for buttons that are still down, ends
the implicit grab, and sends a leave before the slave pointer is
unreffed. For touch it emits GDK_TOUCH_CANCEL for each active touch and
a GDK_BUTTON_RELEASE for the pointer-emulating touch, then holds the
touch master until those events have been dispatched. The base image
already has the libgdk-3.so.0 symlink, so this sysext ships only the
versioned library. libgtk-3.so.0 is unchanged.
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
echo BUILD_OK
