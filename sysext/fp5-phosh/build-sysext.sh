#!/bin/sh
# Repack fp5-phosh_0.26.1205.1.raw with a rebuilt /usr/libexec/phosh.
# Everything else in the image (resume helpers, drop-ins, extension-release,
# 0001 invalid-scale patch) is copied unchanged from BASE_RAW.
#
# Usage: build-sysext.sh BASE_RAW NEW_PHOSH_STRIPPED OUT_RAW
# Run as root (or in a root container) so the image is owned by uid 0.
set -eu
BASE=${1:?base fp5-phosh raw (installed 0.26.1205.1)}
BIN=${2:?new stripped arm64 phosh}
OUT=${3:?output raw}
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
fsck.erofs --extract="$STAGE" "$BASE" >/dev/null
install -m0755 "$BIN" "$STAGE/usr/libexec/phosh"
install -m0644 "$HERE/patches/0002-gvc-avoid-null-active-profile.patch" \
  "$STAGE/usr/share/doc/fp5-phosh/0002-gvc-avoid-null-active-profile.patch"
if ! grep -q "0002-gvc-avoid-null-active-profile" "$STAGE/usr/share/doc/fp5-phosh/README"; then
cat >> "$STAGE/usr/share/doc/fp5-phosh/README" <<'R'

---
Rebuild 7-9 Dec 2026 (fix/gvc-null-active-profile): same base as above
(Phosh 726bf753 + 0001 invalid-scale patch), plus
0002-gvc-avoid-null-active-profile.patch on the bundled gvc subproject
(d2442f4, libgnome-volume-control). The patch adds NULL checks before the
two info->active_profile->name dereferences in update_card(), as in
GNOME libgnome-volume-control MR !38 (issues #47, #50).

Why: after resume, pipewire-pulse can report a Bluetooth A2DP card with
0 profiles ("profiles inconsistent (0 < 2)"). libpulse then leaves
pa_card_info.active_profile NULL and gvc crashed phosh at phosh+0x130ef0
(7 Dec 21:32:45 and 21:46:11).

Only /usr/libexec/phosh changed. The resume helpers, drop-ins,
extension-release (0.26.1205.1) and the invalid-scale patch are unchanged.
R
fi
chown -R 0:0 "$STAGE"
rm -f "$OUT"
mkfs.erofs -zlz4hc,12 -T0 -U 00000000-0000-0000-0000-000000000000 --all-root "$OUT" "$STAGE"
fsck.erofs "$OUT"
sha256sum "$OUT"
