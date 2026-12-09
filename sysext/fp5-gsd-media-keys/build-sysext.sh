#!/bin/sh
# Pack fp5-gsd-media-keys_0.26.1205.1.raw (EROFS, LZ4 HC, blocksize 12).
# Payload: one executable, /usr/libexec/gsd-media-keys, built from Debian
# gnome-settings-daemon 51.0-2 with
# patches/0002-gvc-avoid-null-active-profile.patch on subprojects/gvc.
#
# Binary build (debian:forky arm64 container, in-tree build dir):
#   export DEB_BUILD_MAINT_OPTIONS=hardening=+all
#   export DEB_LDFLAGS_MAINT_APPEND='-Wl,-z,defs -Wl,-O1 -Wl,--warn-unresolved-symbols'
#   export DEB_LDFLAGS_MAINT_STRIP='-Wl,-Bsymbolic-functions'
#   eval "$(dpkg-buildflags --export=sh)"
#   meson setup obj-aarch64-linux-gnu --prefix=/usr --libdir=/usr/lib --buildtype=plain --wrap-mode=nofallback
#   ninja -C obj-aarch64-linux-gnu plugins/media-keys/gsd-media-keys
#   patchelf --set-rpath /usr/lib/gnome-settings-daemon-51 obj-aarch64-linux-gnu/plugins/media-keys/gsd-media-keys
#   strip --strip-unneeded --remove-section=.comment ...
# Build in the source tree (obj-aarch64-linux-gnu inside it) so the Debian
# -ffile-prefix-map=/=. gives the same source paths as the Debian package.
#
# Usage: build-sysext.sh GSD_MEDIA_KEYS_STRIPPED [OUT_RAW]
set -eu
BIN=${1:?stripped gsd-media-keys}
OUT=${2:-./fp5-gsd-media-keys_0.26.1205.1.raw}
V=0.26.1205.1
NAME=fp5-gsd-media-keys
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/usr/libexec" "$STAGE/usr/lib/extension-release.d" "$STAGE/usr/share/doc/$NAME"
install -m0755 "$BIN" "$STAGE/usr/libexec/gsd-media-keys"
install -m0644 "$HERE/patches/0002-gvc-avoid-null-active-profile.patch" "$STAGE/usr/share/doc/$NAME/"
cat > "$STAGE/usr/share/doc/$NAME/README" <<'R'
fp5-gsd-media-keys 0.26.1205.1

Replaces /usr/libexec/gsd-media-keys. Built from Debian
gnome-settings-daemon 51.0-2 (the same source as the phone binary) with
0002-gvc-avoid-null-active-profile.patch on the bundled gvc subproject.
The patch adds NULL checks before the two info->active_profile->name
dereferences in update_card(), as in libgnome-volume-control MR !38.

Why: gsd-media-keys links gvc statically and crashed with SIGSEGV at
7 Dec 21:32:44 and 21:46:10, just before phosh hit the same null
dereference (phosh+0x130ef0). Trigger: pipewire-pulse reporting a
Bluetooth A2DP card with 0 profiles after resume.

Built in-tree (obj-aarch64-linux-gnu) in debian:forky arm64 with Debian
build flags, RUNPATH set to /usr/lib/gnome-settings-daemon-51, stripped
like the package. gsd-power is not part of this sysext.
R
printf 'ID=bengalos\nVERSION_ID=%s\nARCHITECTURE=arm64\nSYSEXT_SCOPE=system\n' "$V" \
  > "$STAGE/usr/lib/extension-release.d/extension-release.${NAME}_${V}"
chown -R 0:0 "$STAGE"
rm -f "$OUT"
mkfs.erofs -zlz4hc,12 -T0 -U 00000000-0000-0000-0000-000000000000 --all-root "$OUT" "$STAGE"
fsck.erofs "$OUT"
sha256sum "$OUT"
