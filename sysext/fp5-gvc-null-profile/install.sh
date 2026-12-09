#!/bin/sh
# Install the gvc NULL-active-profile sysexts from the staging dir on the
# phone (~/.local/state/gvc-null-profile-1209). Run as user fp5.
# Needs Kristian's explicit yes first.
#
#   sh install.sh --dry-run [phosh|both]   (default: phosh only)
#   sh install.sh [phosh|both]
#
# No live "systemd-sysext refresh" (it re-merges /usr and logs the session
# out). The files only take effect at the next boot:
#   run0 systemctl reboot
set -eu
dry=0; mode=phosh
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1 ;;
    phosh|both) mode=$a ;;
    *) echo "usage: install.sh [--dry-run] [phosh|both]" >&2; exit 2 ;;
  esac
done
[ "$(id -un)" = fp5 ] || { echo "run as user fp5" >&2; exit 1; }
src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$src"
sha256sum -c SHA256SUMS --ignore-missing
set -- fp5-phosh_0.26.1205.1.raw
[ "$mode" = both ] && set -- "$@" fp5-gsd-media-keys_0.26.1205.1.raw
bk=/var/lib/fp5-backup/gvc-null-profile-$(TZ=Europe/Oslo date +%Y%m%dT%H%M%S)
if [ "$dry" -eq 1 ]; then
  for f in "$@"; do echo "dry-run: backup /var/lib/extensions/$f if present, then copy $src/$f -> /var/lib/extensions/$f"; done
  echo "dry-run: backup dir $bk"; echo "dry-run: no refresh; reboot separately: run0 systemctl reboot"; exit 0
fi
run0 sh -c '
set -eu
src=$1; bk=$2; shift 2
mkdir -p "$bk" /var/lib/extensions
: > "$bk/manifest"
for f in "$@"; do
  if [ -e "/var/lib/extensions/$f" ]; then
    cp -p "/var/lib/extensions/$f" "$bk/$f"
    echo "replaced $f" >> "$bk/manifest"
  else
    echo "created $f" >> "$bk/manifest"
  fi
  install -m0444 -o root -g root "$src/$f" "/var/lib/extensions/$f"
done
sync
cat "$bk/manifest"
' sh "$src" "$bk" "$@"
echo "backup: $bk"
echo "Not refreshed. Reboot to activate: run0 systemctl reboot"
